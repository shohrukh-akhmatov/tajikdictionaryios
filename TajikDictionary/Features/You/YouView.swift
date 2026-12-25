import SwiftData
import SwiftUI
import UIKit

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
              owner.owner.profileID.utf8.elementsEqual(mountedOrigin.profileID.utf8),
              registeredAdult(owner: owner.owner, observation: settings.qualifiedStoreRegistrationObservation()) ||
              settings.admitsMountedProfileAuthority(owner.owner, adultOnly: true)
        else { return nil }
        return .init(owner: owner, mount: mount)
    }

    /// Local accountless summaries do not require this raw registry. Sensitive
    /// backup credentials do: never trust a synthesized in-memory adult.
    static func registeredAdult(owner: WordGameMountedOwner,
                                observation: QualifiedStoreRegistrationObservation) -> Bool {
        guard owner.kind == .adult, observation.settingsID == owner.settingsID,
              observation.activation == owner.activation,
              let registry = QualifiedStorePathAdmission.registeredIdentities(observation) else { return false }
        return registry.active.id.utf8.elementsEqual(owner.profileID.utf8) &&
            registry.active.role == ProfileKind.adult.rawValue &&
            registry.active.createdAtMs == owner.createdAtMs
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

/// A value projection of local stored practice evidence. No CEFR inference,
/// vocabulary placement baseline, manual Known mark or raw repetition total
/// can manufacture an observed modality.
struct YouPracticeEvidenceRow {
    let entryID: Int64
    let language: String
    let headword: String
    let isSuspended: Bool
    let isMarkedKnown: Bool
    let hasRawKnownState: Bool
    let reviewStage: Int
    let reviewedAt: Date?
    let form: Int
    let recognition: Int
    let context: Int
    let collocation: Int
    let listening: Int
    let production: Int
}

struct YouPracticeEvidence: Equatable {
    let markedKnown: Int
    let reviewed: Int
    let higherReviewStage: Int
    let form: Int
    let recognition: Int
    let context: Int
    let collocation: Int
    let listening: Int
    let production: Int
    let milestoneWords: Int

    @MainActor
    static func compute(cards: [FlashcardProgress], now: Date = .now) -> Self {
        compute(cards.map {
            YouPracticeEvidenceRow(entryID: $0.entryId, language: $0.lang, headword: $0.headword,
                                   isSuspended: $0.isSuspended || $0.vocabState == VocabState.suspended.rawValue,
                                   isMarkedKnown: $0.isKnownSkipped,
                                   hasRawKnownState: $0.vocabState == VocabState.known.rawValue,
                                   reviewStage: $0.masteryStage,
                                   reviewedAt: $0.lastReviewedAt, form: $0.formReps,
                                   recognition: $0.recognitionReps, context: $0.contextReps,
                                   collocation: $0.collocationReps, listening: $0.listeningReps,
                                   production: $0.productionReps)
        }, now: now)
    }

    static func compute(_ rows: [YouPracticeEvidenceRow], now: Date = .now) -> Self {
        // Numeric IDs are unique in the normal store. Exclude ambiguous groups
        // rather than inventing a count from invalid/duplicate word identity.
        let unique = Dictionary(grouping: rows.filter { $0.entryID > 0 }, by: \.entryID)
            .values.compactMap { group -> YouPracticeEvidenceRow? in
                guard group.count == 1, let row = group.first, Language(rawValue: row.language) != nil,
                      !row.headword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return row
            }
        let reviewed = unique.filter { row in
            guard let date = row.reviewedAt,
                  date.timeIntervalSince1970.isFinite, date.timeIntervalSince1970 > 0,
                  date <= now else { return false }
            return row.form > 0 || row.recognition > 0 || row.context > 0 ||
                row.collocation > 0 || row.listening > 0 || row.production > 0
        }
        // Recorded historical activity can remain visible on a subsequently
        // self-marked or suspended word; active higher-stage goals cannot.
        let higherStage = reviewed.filter {
            !$0.isMarkedKnown && !$0.hasRawKnownState && !$0.isSuspended && $0.reviewStage >= 4
        }
        return Self(markedKnown: unique.filter { $0.isMarkedKnown }.count,
                    reviewed: reviewed.count, higherReviewStage: higherStage.count,
                    form: reviewed.filter { $0.form > 0 }.count,
                    recognition: reviewed.filter { $0.recognition > 0 }.count,
                    context: reviewed.filter { $0.context > 0 }.count,
                    collocation: reviewed.filter { $0.collocation > 0 }.count,
                    listening: reviewed.filter { $0.listening > 0 }.count,
                    production: reviewed.filter { $0.production > 0 }.count,
                    milestoneWords: higherStage.filter { $0.production > 0 }.count)
    }
}

/// Local summaries and actions belong to the actual first mounted learner,
/// not a fallback profile or a replacement context delivered to an older sheet.
struct YouMountedActionReceipt: Equatable {
    let origin: WordGameLaunchOrigin
    let mount: UUID

    @MainActor
    static func capture(settings: SettingsStore, context: ModelContext,
                        mountedOrigin: SavedWordProfileOrigin?, expectedOwner: WordGameMountedOwner?,
                        mount: UUID?) -> Self? {
        guard let mount, let expectedOwner,
              let observed = ProgressSummaryReceipt.currentOrigin(settings: settings, context: context,
                                                                  mountedOrigin: mountedOrigin),
              ProgressSummaryReceipt.sameOwner(expectedOwner, observed.owner) else { return nil }
        return .init(origin: observed, mount: mount)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.mount == rhs.mount && ProgressSummaryReceipt.matches(lhs.origin, rhs.origin)
    }

    func matches(observedOwner: WordGameLaunchOrigin?, currentMount: UUID?) -> Bool {
        currentMount == mount && ProgressSummaryReceipt.matches(origin, observedOwner)
    }
}

/// The existing shared preference may be turned off while this transport
/// is held. A local true write could activate an unrelated legacy sender.
enum YouLocalMetricsPreference {
    static func canDisable(expected: YouMountedActionReceipt, current: YouMountedActionReceipt?,
                           currentlyEnabled: Bool, requested: Bool) -> Bool {
        current == expected && expected.origin.owner.kind == .adult && currentlyEnabled && !requested
    }
}

enum YouLocalAction: Equatable {
    case profiles, plans, settings
}

struct YouPendingParentAction: Equatable {
    let id = UUID()
    let receipt: YouMountedActionReceipt
    let action: YouLocalAction

    func canComplete(current: YouMountedActionReceipt?) -> Bool {
        current == receipt && receipt.origin.owner.kind == .child
    }

    func canApprove(presented: Self?, current: YouMountedActionReceipt?) -> Bool {
        presented == self && canComplete(current: current)
    }
}

private struct YouWidgetProjection: Equatable {
    let receipt: YouMountedActionReceipt
    let completedDays: Int
    let goalDays: Int
}

private struct YouBackupCopiedCode {
    let receipt: YouBackupAdultReceipt
    let code: String
}

/// Continuous typing may use the editor's latest admitted preimage. An explicit
/// clear is tied to its rendered value, and a retired editor cannot write again.
@MainActor
enum IfThenEditorAdmission {
    static func permits(renderedID: UUID, currentID: UUID, clearing: Bool,
                        renderedFrame: SettingsStore.IfThenPlanFrame,
                        currentFrame: SettingsStore.IfThenPlanFrame) -> Bool {
        renderedID == currentID && (!clearing || renderedFrame == currentFrame)
    }
}

struct YouView: View {
    var onClose: (() -> Void)? = nil
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var backupMountedOrigin
    @Environment(SettingsStore.self) private var settings
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var ifThenScenePhase
    @Query private var flashcards: [FlashcardProgress]
    @Query private var dailyLogs: [DailyStudyLog]

    @State private var lexiconStats: LexiconStats = .fallback
    @State private var showProfileSwitcher = false
    private struct PurchasePresentation: Identifiable, Equatable {
        let parent: YouMountedActionReceipt
        let offerRevision: UUID
        let request: StudyUpgradePaywallRequest
        var id: UUID { request.id }
    }
    @State private var purchasePresentation: PurchasePresentation?
    @State private var purchaseOfferRevision = UUID()
    private var showPlus: Bool { purchasePresentation != nil }
    @State private var showHistory = false
    @State private var showSettings = false
    @State private var showParentGate = false
    @State private var gatedAction: YouPendingParentAction?
    @State private var approvedParentAction: YouPendingParentAction?
    @State private var backupMount: UUID?
    @State private var copiedBackupCode: YouBackupCopiedCode?
    // The @Query rows belong to this first mounted You owner, not a later
    // profile or same-ID store replacement. Do not remint on navigation return.
    @State private var didCaptureProgressOwner = false
    @State private var progressMountedOwner: WordGameMountedOwner?
    @State private var ifThenEditor: IfThenEditor?
    @State private var ifThenNotice: IfThenNotice?

    private struct IfThenEditor {
        let id: UUID
        let receipt: YouMountedActionReceipt
        let frame: SettingsStore.IfThenPlanFrame
    }

    private enum IfThenIssue { case tooLong, unavailable, unconfirmed }

    private struct IfThenNotice {
        let receipt: YouMountedActionReceipt
        let issue: IfThenIssue
    }

    private var ifThenCompetingPresentation: Bool {
        showProfileSwitcher || showPlus || showHistory || showSettings || showParentGate ||
            gatedAction != nil || approvedParentAction != nil
    }

    private var habit: WeeklyHabitProgress {
        ZeroWillpowerEngine.computeWeeklyHabit(logs: dailyLogs.map(\.snapshot), goalDays: settings.weeklyGoalDays)
    }


    private var summary: GamificationSummary? {
        WordGameEngine.computeSummary(
            progress: flashcards.map(\.snapshot),
            logs: dailyLogs.map(\.snapshot),
            dailyGoal: settings.dailyGoal,
            lexiconStats: lexiconStats,
            placementLevel: settings.placementLevel,
            placementBaselineWords: settings.placementBaselineWords
        )
    }

    private var mountedReceipt: YouMountedActionReceipt? {
        YouMountedActionReceipt.capture(settings: settings, context: modelContext,
                                        mountedOrigin: backupMountedOrigin, expectedOwner: progressMountedOwner,
                                        mount: backupMount)
    }

    private func owns(_ receipt: YouMountedActionReceipt) -> Bool {
        mountedReceipt == receipt
    }

    private func ifThenFrame(for receipt: YouMountedActionReceipt) -> SettingsStore.IfThenPlanFrame? {
        guard owns(receipt), ifThenScenePhase == .active, UIApplication.shared.applicationState == .active,
              !ifThenCompetingPresentation else { return nil }
        return settings.captureIfThenPlan(origin: receipt.origin, context: modelContext, mountedOrigin: backupMountedOrigin)
    }

    private func retireIfThenEditor() {
        ifThenEditor = nil
        ifThenNotice = nil
    }

    private func reconcileIfThenEditor() {
        guard let receipt = mountedReceipt, let frame = ifThenFrame(for: receipt) else {
            retireIfThenEditor()
            return
        }
        if let old = ifThenEditor, old.receipt == receipt {
            if old.frame != frame {
                ifThenEditor = nil
                ifThenNotice = .init(receipt: receipt, issue: .unavailable)
            }
            return
        }
        ifThenEditor = .init(id: UUID(), receipt: receipt, frame: frame)
        ifThenNotice = nil
    }

    private func activeIfThenEditor(for receipt: YouMountedActionReceipt) -> IfThenEditor? {
        guard let editor = ifThenEditor, editor.receipt == receipt,
              ifThenFrame(for: receipt) == editor.frame else { return nil }
        return editor
    }

    private func ifThenText(rendered: IfThenEditor) -> String {
        guard let editor = activeIfThenEditor(for: rendered.receipt), editor.id == rendered.id else { return "" }
        return editor.frame.preimage.text
    }

    private func writeIfThenText(_ text: String, rendered: IfThenEditor, clearing: Bool = false) {
        // Consecutive keystrokes in the same live TextField can arrive before
        // SwiftUI re-renders; use the editor's exact latest confirmed preimage.
        // Clear remains an explicit action against its immutable rendered value.
        guard let editor = activeIfThenEditor(for: rendered.receipt),
              IfThenEditorAdmission.permits(renderedID: rendered.id, currentID: editor.id, clearing: clearing,
                  renderedFrame: rendered.frame, currentFrame: editor.frame) else { return }
        guard SettingsStore.IfThenPlanPreimage.admits(text) else {
            ifThenNotice = .init(receipt: editor.receipt, issue: .tooLong)
            return
        }
        if text.utf8.elementsEqual(editor.frame.preimage.text.utf8) { return }
        let outcome = settings.writeIfThenPlan(text, expected: editor.frame,
                                               context: modelContext, mountedOrigin: backupMountedOrigin)
        guard owns(editor.receipt), ifThenEditor?.id == editor.id, !ifThenCompetingPresentation,
              ifThenScenePhase == .active, UIApplication.shared.applicationState == .active else {
            retireIfThenEditor()
            return
        }
        switch outcome {
        case .confirmed:
            guard let fresh = ifThenFrame(for: editor.receipt), fresh.preimage.text.utf8.elementsEqual(text.utf8) else {
                ifThenEditor = nil
                ifThenNotice = .init(receipt: editor.receipt, issue: .unconfirmed)
                return
            }
            ifThenEditor = .init(id: clearing ? UUID() : editor.id, receipt: editor.receipt, frame: fresh)
            ifThenNotice = nil
        case .unavailable:
            if activeIfThenEditor(for: editor.receipt) == nil { ifThenEditor = nil }
            ifThenNotice = .init(receipt: editor.receipt, issue: .unavailable)
        case .unconfirmed:
            ifThenEditor = nil
            ifThenNotice = .init(receipt: editor.receipt, issue: .unconfirmed)
        }
    }

    var body: some View {
        let renderedMount = mountedReceipt
        let renderedBackupReceipt = renderedMount.flatMap { _ in
            YouBackupAdultReceipt.capture(settings: settings, context: modelContext,
                                          mountedOrigin: backupMountedOrigin, mount: backupMount)
        }
        let renderedProgressReceipt = renderedMount.flatMap { mounted in
            ProgressSummaryReceipt.capture(settings: settings, context: modelContext,
                                           mountedOrigin: backupMountedOrigin, expectedMountedOwner: mounted.origin.owner,
                                           summary: { summary }, vocabularyCount: { flashcards.count },
                                           vocabularyEvidence: { YouPracticeEvidence.compute(cards: flashcards) })
        }
        NavigationStack {
            List {
                if let currentMount = renderedMount {
                // Reuse the exact frozen mounted evidence when progress admission succeeds.
                // A missing summary still permits the already-admitted local practice display.
                let evidence = renderedProgressReceipt?.vocabularyEvidence
                    ?? YouPracticeEvidence.compute(cards: flashcards)
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(settings.activeProfile.localizedDisplayName)
                                .font(.headline)
                            if renderedProgressReceipt != nil {
                                Text("Weekly streak: \(habit.weeklyStreakWeeks) wk")
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.accent)
                            }
                        }
                        Spacer()
                        ProfileHeaderChip(activeProfile: settings.activeProfile, profileCount: min(settings.studyPlan.profileLimit, settings.profiles.count)) {
                            runGuarded(.profiles, rendered: currentMount)
                        }
                    }
                    if renderedProgressReceipt != nil {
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
                    } else {
                        Text(AppLanguage.localized("Saved data unavailable"))
                            .font(.caption).foregroundStyle(AppTheme.textSecondary)
                    }
                }

                Section(AppLanguage.localized("you_evidence_title")) {
                    Group {
                        if dynamicTypeSize.isAccessibilitySize {
                            VStack(alignment: .leading, spacing: 12) { skillCounts(evidence) }
                        } else {
                            // Share available width instead of each caption’s
                            // ideal width. Align each column’s first (numeric)
                            // text baseline even when a localized caption wraps.
                            HStack(alignment: .firstTextBaseline, spacing: 12) { skillCounts(evidence) }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section(AppLanguage.localized("you_evidence_skills")) {
                    Text(AppLanguage.localized("you_evidence_skills_note"))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                    let dimensions: [(String, String, Int)] = [
                        ("form", AppLanguage.localized("you_evidence_form"), evidence.form),
                        ("recognition", AppLanguage.localized("you_evidence_recognition"), evidence.recognition),
                        ("context", AppLanguage.localized("you_evidence_context"), evidence.context),
                        ("collocation", AppLanguage.localized("you_evidence_collocation"), evidence.collocation),
                        ("listening", AppLanguage.localized("you_evidence_listening"), evidence.listening),
                        ("production", AppLanguage.localized("you_evidence_production"), evidence.production)
                    ]
                    ForEach(dimensions, id: \.0) { dim in
                        HStack {
                            Text(dim.1)
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textPrimary)
                            Spacer()
                            Text(String(format: AppLanguage.localized("you_evidence_word_count"), Int64(dim.2)))
                                .font(.caption.weight(.bold))
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }

                Section(AppLanguage.localized("you_evidence_milestones")) {
                    Text(AppLanguage.localized("you_evidence_milestones_note"))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                    ForEach(ZeroWillpowerEngine.realWorldMilestones(estimatedKnownWords: evidence.milestoneWords)) { m in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(milestoneTitle(m.id))
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.textPrimary)
                                Spacer()
                                Text("\(min(m.currentKnownWords, m.targetKnownWords))/\(m.targetKnownWords)")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                            // A vocabulary count toward an estimate, not a
                            // demonstrated real-world proficiency percentage.
                            ProgressView(value: m.progress)
                                .tint(AppTheme.accent)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }

                purchaseAndRewardSection(currentMount)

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
                                        guard owns(currentMount), let currentReceipt = YouBackupAdultReceipt.capture(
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
                        Button {
                            guard owns(currentMount), YouBackupAdultReceipt.capture(
                                settings: settings, context: modelContext,
                                mountedOrigin: backupMountedOrigin, mount: backupMount
                            ) == renderedBackupReceipt else { return }
                            runGuarded(.settings, rendered: currentMount)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(AppLanguage.localized("Settings"), systemImage: "gearshape")
                                Text(AppLanguage.localized("Export profiles as JSON"))
                                Text(AppLanguage.localized("Check backup file"))
                            }
                        }
                    }
                }

                Section(AppLanguage.localized("If–Then Learning Plan")) {
                    Text(AppLanguage.localized("Optional implementation intention (e.g. \"After dinner, I will review 5 words\")."))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                    if let editor = activeIfThenEditor(for: currentMount) {
                        TextField(AppLanguage.localized("After dinner, I will review 5 words"), text: Binding(
                            get: { ifThenText(rendered: editor) },
                            set: { writeIfThenText($0, rendered: editor) }
                        ))
                        .id(editor.id)
                        if !editor.frame.preimage.text.isEmpty {
                            Button(AppLanguage.localized("Clear"), role: .destructive) {
                                writeIfThenText("", rendered: editor, clearing: true)
                            }
                        }
                    } else if ifThenNotice?.receipt != currentMount {
                        Text(AppLanguage.localized("Your learning plan is unavailable. Reopen You to try again."))
                            .font(.caption).foregroundStyle(AppTheme.textSecondary)
                    }
                    if let notice = ifThenNotice, notice.receipt == currentMount {
                        switch notice.issue {
                        case .tooLong:
                            Text(AppLanguage.localized("Enter a shorter learning plan (up to 120 characters)."))
                                .font(.caption).foregroundStyle(AppTheme.textSecondary)
                        case .unavailable:
                            Text(AppLanguage.localized("Your learning plan is unavailable. Reopen You to try again."))
                                .font(.caption).foregroundStyle(AppTheme.textSecondary)
                        case .unconfirmed:
                            Text(AppLanguage.localized("Could not confirm the plan. Check it before retrying."))
                                .font(.caption).foregroundStyle(AppTheme.textSecondary)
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
                            Toggle(AppLanguage.localized("Anonymous Progress Metrics"), isOn: Binding(
                                get: { owns(currentMount) && settings.analyticsOptIn },
                                set: { enabled in
                                    guard YouLocalMetricsPreference.canDisable(expected: currentMount,
                                        current: mountedReceipt, currentlyEnabled: settings.analyticsOptIn,
                                        requested: enabled) else { return }
                                    settings.analyticsOptIn = false
                                }
                            ))
                            .disabled(!settings.analyticsOptIn || !owns(currentMount))
                            Text(AppLanguage.localized("Online metrics are unavailable. You can turn off an existing preference."))
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                    }
                    if let progressReceipt = renderedProgressReceipt {
                        NavigationLink {
                            LearnProgressView(receipt: progressReceipt)
                        } label: {
                            Label(AppLanguage.localized("Detailed Progress"), systemImage: "chart.bar.fill")
                        }
                    }
                    Button {
                        guard owns(currentMount) else { return }
                        retireIfThenEditor()
                        showHistory = true
                    } label: {
                        Label(AppLanguage.localized("History"), systemImage: "clock")
                    }
                    Button {
                        runGuarded(.settings, rendered: currentMount)
                    } label: {
                        Label(AppLanguage.localized("Settings"), systemImage: "gearshape")
                    }
                }
                } else {
                    Section {
                        Text(AppLanguage.localized("Close this screen and try again."))
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }
            }
            .navigationTitle(AppLanguage.localized("You"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let onClose {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(AppLanguage.localized("Close")) {
                            retireIfThenEditor()
                            onClose()
                        }
                    }
                }
            }
            .navigationDestination(for: Int64.self) { EntryDetailView(entryId: $0) }
            .task(id: renderedMount) {
                guard let renderedMount, owns(renderedMount) else { return }
                let loaded = (try? await repository?.lexiconStats()) ?? .fallback
                guard !Task.isCancelled, owns(renderedMount) else { return }
                lexiconStats = loaded
            }

            .onAppear {
                if backupMount == nil { backupMount = UUID() }
                if !didCaptureProgressOwner {
                    didCaptureProgressOwner = true
                    progressMountedOwner = ProgressSummaryReceipt.currentOrigin(
                        settings: settings, context: modelContext, mountedOrigin: backupMountedOrigin
                    )?.owner
                }
                reconcileIfThenEditor()
            }
            .onDisappear {
                retireIfThenEditor()
                backupMount = nil
                copiedBackupCode = nil
                gatedAction = nil
                approvedParentAction = nil
                retirePurchasePresentation()
            }
            .onChange(of: ifThenScenePhase) { _, phase in
                if phase != .active { retirePurchasePresentation() }
                reconcileIfThenEditor()
            }
            .onChange(of: ifThenCompetingPresentation) { _, _ in reconcileIfThenEditor() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                retirePurchasePresentation()
                retireIfThenEditor()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                reconcileIfThenEditor()
            }
            .onChange(of: renderedMount) { _, observed in
                reconcileIfThenEditor()
                if let pending = gatedAction, pending.receipt != observed {
                    gatedAction = nil
                    showParentGate = false
                }
                if let approved = approvedParentAction, approved.receipt != observed {
                    approvedParentAction = nil
                }
                if let pending = purchasePresentation, pending.parent != observed {
                    retirePurchasePresentation()
                }
                if observed == nil {
                    showProfileSwitcher = false
                    showHistory = false
                    showSettings = false
                }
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
            .sheet(item: $purchasePresentation) { presented in
                PlusPaywallSheetView(upgradeAdmission: .init(request: presented.request, parentCurrent: {
                    purchasePresentation == presented && presented.offerRevision == purchaseOfferRevision &&
                        owns(presented.parent) && !purchaseOtherPresentation &&
                        ifThenScenePhase == .active && UIApplication.shared.applicationState == .active
                }))
                .id(presented.id)
            }
            .sheet(isPresented: $showHistory) { HistoryView() }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showParentGate, onDismiss: {
                // Open the next sheet only after this presentation is dismissed.
                // A cancelled gate or an intervening owner change has no action.
                let approved = approvedParentAction
                gatedAction = nil
                approvedParentAction = nil
                guard let approved, approved.canComplete(current: mountedReceipt) else { return }
                perform(approved.action, rendered: approved.receipt)
            }) {
                if let presented = gatedAction {
                    ParentGateSheet {
                        guard presented.canApprove(presented: gatedAction, current: mountedReceipt) else { return }
                        gatedAction = nil
                        approvedParentAction = presented
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func purchaseAndRewardSection(_ currentMount: YouMountedActionReceipt) -> some View {
        let renderedOfferRevision = purchaseOfferRevision
        if StudyPlanOfferPolicy.offersEnabled || settings.practiceMilestones != nil {
            Section {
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
                if StudyPlanOfferPolicy.offersEnabled && currentMount.origin.owner.kind == .adult {
                    Button {
                        openPurchasePlans(currentMount, revision: renderedOfferRevision)
                    } label: {
                        Label(AppLanguage.localized("Jahon plans"), systemImage: "sparkles")
                    }
                }
            }
        }
    }

    private var purchaseOtherPresentation: Bool {
        showProfileSwitcher || showHistory || showSettings || showParentGate ||
            gatedAction != nil || approvedParentAction != nil
    }

    private func retirePurchasePresentation() {
        purchasePresentation = nil
        purchaseOfferRevision = UUID()
    }

    private func openPurchasePlans(_ rendered: YouMountedActionReceipt, revision: UUID) {
        guard StudyPlanOfferPolicy.offersEnabled, revision == purchaseOfferRevision,
              owns(rendered), rendered.origin.owner.kind == .adult,
              purchasePresentation == nil, !purchaseOtherPresentation,
              ifThenScenePhase == .active, UIApplication.shared.applicationState == .active else { return }
        retireIfThenEditor()
        let receipt = PaywallAdultReceipt(id: UUID(), owner: rendered.origin.owner)
        purchasePresentation = .init(parent: rendered, offerRevision: revision,
                                     request: .init(receipt: receipt, visit: rendered.mount))
    }

    private func runGuarded(_ action: YouLocalAction, rendered: YouMountedActionReceipt) {
        guard owns(rendered), !showParentGate, gatedAction == nil, approvedParentAction == nil else { return }
        if rendered.origin.owner.kind == .child {
            retireIfThenEditor()
            approvedParentAction = nil
            gatedAction = .init(receipt: rendered, action: action)
            showParentGate = true
        } else {
            perform(action, rendered: rendered)
        }
    }

    private func perform(_ action: YouLocalAction, rendered: YouMountedActionReceipt) {
        guard owns(rendered) else { return }
        retireIfThenEditor()
        switch action {
        case .profiles: showProfileSwitcher = true
        case .plans: return // Requires a fresh, explicit adult offer control.
        case .settings: showSettings = true
        }
    }

    @ViewBuilder private func skillCounts(_ evidence: YouPracticeEvidence) -> some View {
        skillStat(AppLanguage.localized("you_evidence_marked_known"), evidence.markedKnown)
        skillStat(AppLanguage.localized("you_evidence_reviewed"), evidence.reviewed)
        skillStat(AppLanguage.localized("you_evidence_high_review_stage"), evidence.higherReviewStage)
    }

    private func skillStat(_ title: String, _ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(count)")
                .font(.title3.bold().monospacedDigit())
                .foregroundStyle(AppTheme.accent)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(title)
                .font(.caption2)
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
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
