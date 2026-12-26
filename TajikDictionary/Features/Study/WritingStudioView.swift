import SwiftUI
import SwiftData
import UIKit

struct WritingPrompt: Identifiable {
    let id: String
    let level: String
    let title: String
    let promptText: String
    let targetWords: [String]
}

struct WritingStudioOwner: Equatable {
    let settingsID: ObjectIdentifier
    let profileID: [UInt8]
    let profileCreatedAtMs: Int64
    let role: String
    let activation: UUID
    let session: UUID
    let mode: DictionaryMode
    let studyPlan: StudyPlan
    let writingAccessActivation: UUID
    let contextID: ObjectIdentifier
    let containerID: ObjectIdentifier

    @MainActor
    static func verified(_ origin: SavedWordProfileOrigin?, context: ModelContext,
                         settings: SettingsStore) -> Self? {
        guard let origin,
              origin.isCurrent(settings: settings, context: context),
              origin.profileID.utf8.elementsEqual(settings.activeProfileId.utf8) else { return nil }
        let profiles = settings.profiles.filter { $0.id.utf8.elementsEqual(origin.profileID.utf8) }
        guard profiles.count == 1, let profile = profiles.first,
              settings.registeredModelContainerID(for: profile.id) == origin.containerID else { return nil }
        return Self(settingsID: ObjectIdentifier(settings), profileID: Array(profile.id.utf8),
                    profileCreatedAtMs: profile.createdAtMs, role: profile.kind.rawValue,
                    activation: origin.activation, session: settings.practiceSessionID,
                    mode: settings.studyMode, studyPlan: settings.studyPlan,
                    writingAccessActivation: settings.writingAccessActivation,
                    contextID: ObjectIdentifier(context),
                    containerID: origin.containerID)
    }
}

/// A suspended visit does not expose its draft or admit a stale callback.
struct WritingStudioVisitLifecycle: Equatable {
    private(set) var didAttemptVisit = false
    private(set) var visit: UUID?
    private(set) var resumeTicket: UUID?

    mutating func begin(owner: WritingStudioOwner?, current: WritingStudioOwner?,
                        foreground: Bool) -> UUID? {
        guard !didAttemptVisit, foreground, let owner, owner == current else { return nil }
        didAttemptVisit = true
        let fresh = UUID()
        visit = fresh
        return fresh
    }

    /// Repeated background notifications preserve a single explicit resume ticket.
    mutating func suspend(owner: WritingStudioOwner?, current: WritingStudioOwner?) -> Bool {
        guard !didAttemptVisit || (owner != nil && owner == current) else {
            retire()
            return false
        }
        if visit != nil {
            visit = nil
            resumeTicket = UUID()
        }
        return !didAttemptVisit || resumeTicket != nil
    }

    mutating func resume(_ expected: UUID, owner: WritingStudioOwner?,
                         current: WritingStudioOwner?, foreground: Bool) -> UUID? {
        guard resumeTicket == expected, visit == nil else { return nil }
        guard let owner, owner == current else { retire(); return nil }
        guard foreground else { return nil }
        resumeTicket = nil
        let fresh = UUID()
        visit = fresh
        return fresh
    }

    mutating func retire() {
        didAttemptVisit = true
        visit = nil
        resumeTicket = nil
    }
}

/// Only the same live draft, prompt, mounted learner and visit may receive
/// advisory output. Edits rotate revision even on an A -> B -> A change.
struct WritingStudioCheck: Equatable {
    let owner: WritingStudioOwner
    let visit: UUID
    let revision: UUID
    let draft: [UInt8]
    let level: String
    let promptID: String
    let dueWords: [[UInt8]]
    let targetWords: [[UInt8]]

    func admits(_ current: Self?, isCancelled: Bool) -> Bool {
        !isCancelled && current == self
    }
}

/// Admission for one advisory result. The installed daily budget is only
/// consumed after an exact current, non-cancelled evaluation succeeds.
enum WritingStudioFeedbackAdmission {
    // Match the existing Sentence Check's offline analyzer ceiling. A prefix
    // probe does not allocate a second copy of a potentially enormous paste.
    static let maximumDraftBytes = 4_000

    static func fitsDraftLimit(_ text: String) -> Bool {
        text.utf8.prefix(maximumDraftBytes + 1).count <= maximumDraftBytes
    }

    static func canEvaluate(request: WritingStudioCheck?, current: WritingStudioCheck?,
                            completed: WritingStudioCheck?, isCancelled: Bool = false,
                            remaining: Int?) -> Bool {
        guard let request, request.draft.count <= maximumDraftBytes,
              request.admits(current, isCancelled: isCancelled),
              completed != request, remaining.map({ $0 > 0 }) ?? true else { return false }
        return String(decoding: request.draft, as: UTF8.self).contains(where: { $0.isLetter || $0.isNumber })
    }

    static func acceptResult(request: WritingStudioCheck, current: WritingStudioCheck?,
                             completed: WritingStudioCheck?, isCancelled: Bool,
                             wordCount: Int, remaining: Int?, consume: () -> Bool) -> Bool {
        guard wordCount > 0, canEvaluate(request: request, current: current,
            completed: completed, isCancelled: isCancelled, remaining: remaining) else { return false }
        return consume()
    }
}

/// Exact frozen learning-row snapshot. Never resolves a numeric dictionary ID.
struct WritingDueCandidate: Equatable {
    let entryID: Int64
    let lang: String
    let headword: String
    let state: String
    let stabilityDays: Double
    let reviewedAt: Date?
    let dueAt: Date
    let repetitions: Int
    let known: Bool
    let suspended: Bool
}

/// Admit only a complete, bounded snapshot. Selecting a prefix can bypass
/// duplicate-entry and English-spelling ambiguity checks in WritingDuePolicy.
enum WritingDueReadAdmission {
    static let maximumRows = 2_048

    static func descriptor() -> FetchDescriptor<FlashcardProgress> {
        var descriptor = FetchDescriptor<FlashcardProgress>()
        descriptor.fetchLimit = maximumRows + 1
        return descriptor
    }

    static func projectComplete<Row, Value>(_ rows: [Row],
        project: (Row) -> Value) -> [Value]? {
        guard rows.count <= maximumRows else { return nil }
        return rows.map(project)
    }
}

enum WritingDuePolicy {
    private static let englishLocale = Locale(identifier: "en_US_POSIX")

    static func tokens(_ text: String) -> [String] {
        let folded = text.precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "’", with: "'").lowercased(with: englishLocale)
        return folded.split(whereSeparator: {
            !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "-"
        }).map(String.init).filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }
    }

    static func contains(_ target: String, in draft: String) -> Bool {
        let wanted = tokens(target)
        let actual = tokens(draft)
        guard !wanted.isEmpty, actual.count >= wanted.count else { return false }
        return (0...(actual.count - wanted.count)).contains { start in
            actual[start..<(start + wanted.count)].elementsEqual(wanted)
        }
    }

    static func containsStored(_ target: String, in draft: String) -> Bool {
        // Exact raw ASCII stored-word matching; Unicode lookalikes must not
        // normalize into the target. Hyphen/underscore/apostrophe stay inside
        // a token, so marketplace, super-market and market_id are not market.
        guard let key = targetKey(target) else { return false }
        let wanted = key.utf8.map { UInt32($0) }
        return draft.unicodeScalars.split(whereSeparator: { scalar in
            // Match the paired Android [L, M, N, _, ', ’, -] token boundary.
            // Scalar categories, not grapheme clusters: even a standalone
            // combining mark adjacent to a word belongs to that token.
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .nonspacingMark, .spacingMark, .enclosingMark,
                 .decimalNumber, .letterNumber, .otherNumber:
                return false
            default:
                return ![UInt32(0x5F), 0x27, 0x2019, 0x2D].contains(scalar.value)
            }
        }).contains { part in
            let values = part.map { scalar -> UInt32 in
                let value = scalar.value
                return (65...90).contains(value) ? value + 32 : value
            }
            return values == wanted
        }
    }

    private static func targetKey(_ text: String) -> String? {
        // Match the paired Android conservative simple-English word contract.
        // No guessed spelling, inflection, translation or phrase identity.
        let bytes = Array(text.utf8)
        guard (2...40).contains(bytes.count), bytes.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0)
        }) else { return nil }
        return text.lowercased(with: englishLocale)
    }

    static func select(_ rows: [WritingDueCandidate], mode: DictionaryMode, now: Date) -> [WritingDueCandidate] {
        guard mode.languages.contains(.english), now.timeIntervalSince1970.isFinite,
              now.timeIntervalSince1970 > 0, Set(rows.map(\.entryID)).count == rows.count else { return [] }
        let eligible = rows.filter { row in
            guard row.entryID > 0, row.lang == Language.english.rawValue,
                  row.state == VocabState.review.rawValue, !row.known, !row.suspended,
                  row.stabilityDays.isFinite, row.stabilityDays >= 3, row.repetitions > 0,
                  let reviewed = row.reviewedAt, reviewed.timeIntervalSince1970.isFinite,
                  reviewed.timeIntervalSince1970 > 0, reviewed <= now,
                  row.dueAt.timeIntervalSince1970.isFinite, row.dueAt >= reviewed, row.dueAt <= now,
                  targetKey(row.headword) != nil else { return false }
            return true
        }
        let englishSpellings = rows.compactMap { row -> String? in
            guard row.lang == Language.english.rawValue else { return nil }
            return targetKey(row.headword.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let spellings = Dictionary(grouping: englishSpellings, by: { $0 })
        let selected = eligible.filter {
            spellings[targetKey($0.headword) ?? ""]?.count == 1
        }.sorted {
            $0.dueAt == $1.dueAt ? $0.entryID < $1.entryID : $0.dueAt < $1.dueAt
        }.prefix(3)
        return selected.count >= 2 ? Array(selected) : []
    }
}

enum WritingDueTopic: String, CaseIterable {
    case work = "Work"
    case travel = "Travel"
    case dailyLife = "Daily Life"
}

/// A monotonic, advisory, pausable clock. No forced submit or learning credit.
struct WritingStudioTimer: Equatable {
    static let duration: TimeInterval = 60
    private(set) var generation = UUID()
    private(set) var remaining: TimeInterval = 60
    private(set) var deadline: TimeInterval?
    private(set) var observed: TimeInterval?

    var running: Bool { deadline != nil }
    var displaySeconds: Int { Int(ceil(remaining)) }

    private func valid(_ now: TimeInterval) -> Bool {
        now.isFinite && now >= 0 && now <= Double.greatestFiniteMagnitude - Self.duration &&
            (observed.map { now >= $0 } ?? true)
    }

    mutating func start(at now: TimeInterval) -> Bool {
        guard !running, valid(now) else { return false }
        if remaining <= 0 { remaining = Self.duration }
        let end = now + remaining
        guard end.isFinite, end > now else { return false }
        generation = UUID()
        observed = now
        deadline = end
        return true
    }

    mutating func update(at now: TimeInterval) -> Bool {
        guard valid(now) else { return false }
        observed = now
        if let deadline {
            remaining = min(Self.duration, max(0, deadline - now))
            if remaining == 0 {
                self.deadline = nil
                generation = UUID()
            }
        }
        return true
    }

    mutating func pause(at now: TimeInterval) -> Bool {
        guard update(at: now) else { return false }
        deadline = nil
        generation = UUID()
        return true
    }
}

/// Logical cancellation does not immediately stop Harper's serial native work.
/// Keep the exact physical slot until its continuation actually returns.
struct WritingStudioAnalysisSlot {
    private(set) var ticket: UUID?
    var isBusy: Bool { ticket != nil }

    mutating func begin() -> UUID? {
        guard !isBusy else { return nil }
        let id = UUID()
        ticket = id
        return id
    }

    mutating func finish(_ id: UUID) -> Bool {
        guard ticket == id else { return false }
        ticket = nil
        return true
    }
}

@MainActor
struct WritingStudioView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin

    @State private var selectedLevel = "B1"
    @State private var userText = ""
    @State private var suggestions: [WritingGrammarIssue]?
    @State private var resultCheck: WritingStudioCheck?
    @State private var analysisSlot = WritingStudioAnalysisSlot()
    private var isAnalyzing: Bool { analysisSlot.isBusy }
    @State private var analysisTask: Task<Void, Never>?
    @State private var timer = WritingStudioTimer()
    @State private var timerTask: Task<Void, Never>?
    @State private var owner: WritingStudioOwner?
    @State private var didCaptureOwner = false
    @State private var visitLifecycle = WritingStudioVisitLifecycle()
    @State private var frozenDue: [WritingDueCandidate] = []
    @State private var dueRowsUnavailable = false
    @State private var useDueWords = false
    @State private var topic = WritingDueTopic.dailyLife
    private var visit: UUID? { visitLifecycle.visit }
    @State private var revision = UUID()
    @State private var allowanceDate = Date.now
    @FocusState private var editorFocused: Bool

    private var currentOwner: WritingStudioOwner? {
        WritingStudioOwner.verified(mountedOrigin, context: modelContext, settings: settings)
    }

    private var ownsMountedStore: Bool {
        scenePhase == .active && UIApplication.shared.applicationState == .active &&
            visit != nil && owner != nil && owner == currentOwner
    }

    private var currentCheck: WritingStudioCheck? {
        guard ownsMountedStore, let owner, let visit,
              WritingStudioFeedbackAdmission.fitsDraftLimit(userText) else { return nil }
        return WritingStudioCheck(owner: owner, visit: visit, revision: revision,
                                  draft: Array(userText.utf8), level: selectedLevel,
                                  promptID: useDueWords ? "due-\(topic.rawValue)" : activePrompt.id,
                                  dueWords: dueWords.map { Array($0.utf8) },
                                  targetWords: useDueWords ? [] : activePrompt.targetWords.map { Array($0.utf8) })
    }

    private func ownsVisit(_ expected: UUID?) -> Bool {
        expected != nil && visit == expected && ownsMountedStore
    }

    private func draftBinding(_ expected: UUID?) -> Binding<String> {
        Binding(get: { ownsVisit(expected) ? userText : "" }, set: { proposed in
            guard ownsVisit(expected), !userText.utf8.elementsEqual(proposed.utf8) else { return }
            invalidateAnalysis()
            userText = proposed
        })
    }

    private func levelBinding(_ expected: UUID?) -> Binding<String> {
        Binding(get: { selectedLevel }, set: { proposed in
            guard ownsVisit(expected), !useDueWords, prompts.contains(where: { $0.level == proposed }),
                  proposed != selectedLevel else { return }
            invalidateAnalysis()
            selectedLevel = proposed
        })
    }

    private func trackBinding(_ expected: UUID?) -> Binding<Bool> {
        Binding(get: { useDueWords }, set: { proposed in
            guard ownsVisit(expected), proposed != useDueWords, !proposed || frozenDue.count >= 2 else { return }
            invalidateAnalysis()
            resetTimer()
            useDueWords = proposed
        })
    }

    private func topicBinding(_ expected: UUID?) -> Binding<WritingDueTopic> {
        Binding(get: { topic }, set: { proposed in
            guard ownsVisit(expected), useDueWords, proposed != topic else { return }
            invalidateAnalysis()
            resetTimer()
            topic = proposed
        })
    }

    private func resetTimer() {
        timerTask?.cancel()
        timerTask = nil
        timer = WritingStudioTimer()
    }

    private func invalidateAnalysis() {
        revision = UUID()
        // Editing retires the logical result but does not release the physical
        // analysis slot while Harper may still be running the cancelled work.
        analysisTask?.cancel()
        suggestions = nil
        resultCheck = nil
    }

    private func revokeVisit() {
        visitLifecycle.retire()
        resetTimer()
        invalidateAnalysis()
        frozenDue = []
        dueRowsUnavailable = false
        useDueWords = false
        userText = ""
    }

    private func suspendVisit() {
        // Only a proven exact owner/entitlement can retain an in-memory draft.
        // Even then no private content, timer, callback or result is active.
        guard visitLifecycle.suspend(owner: owner, current: currentOwner) else {
            revokeVisit()
            return
        }
        resetTimer()
        invalidateAnalysis()
    }

    private func resumeVisit(_ ticket: UUID) {
        let previousDue = frozenDue
        let previousTrack = useDueWords
        guard let id = visitLifecycle.resume(ticket, owner: owner, current: currentOwner,
            foreground: scenePhase == .active && UIApplication.shared.applicationState == .active)
        else {
            if visitLifecycle.didAttemptVisit && visitLifecycle.resumeTicket == nil && visit == nil {
                revokeVisit()
            }
            return
        }
        allowanceDate = .now
        // A fresh visit requalifies the due rows. The old draft is retained;
        // a changed due set never silently becomes its new timed task.
        loadDueWords(for: id, previousTrack: previousTrack, previousDue: previousDue)
    }

    private var dueWords: [String] {
        ownsMountedStore && useDueWords ? frozenDue.map(\.headword) : []
    }

    private func beginVisitIfEligible() {
        guard let owner, owner.mode.languages.contains(.english),
              let id = visitLifecycle.begin(owner: owner, current: currentOwner,
                  foreground: scenePhase == .active && UIApplication.shared.applicationState == .active) else { return }
        loadDueWords(for: id)
    }

    private func loadDueWords(for id: UUID, previousTrack: Bool? = nil,
                              previousDue: [WritingDueCandidate]? = nil) {
        // Capture exact mounted owner's stored rows. Pending context or failed
        // fetch does not qualify due words; ordinary generic advice remains.
        frozenDue = []
        dueRowsUnavailable = false
        useDueWords = false
        guard let owner, ownsVisit(id) else { return }
        guard !modelContext.hasChanges else { dueRowsUnavailable = true; return }
        do {
            let stored = try modelContext.fetch(WritingDueReadAdmission.descriptor())
            guard ownsVisit(id), !modelContext.hasChanges else { revokeVisit(); return }
            guard let rows = WritingDueReadAdmission.projectComplete(stored, project: {
                WritingDueCandidate(entryID: $0.entryId, lang: $0.lang, headword: $0.headword,
                    state: $0.vocabState, stabilityDays: $0.stabilityDays,
                    reviewedAt: $0.lastReviewedAt, dueAt: $0.nextReviewAt, repetitions: $0.repetitions,
                    known: $0.isKnownSkipped, suspended: $0.isSuspended)
            }) else {
                // A sentinel row means the complete ambiguity check is
                // unavailable. Preserve the draft and ordinary writing prompt.
                dueRowsUnavailable = true
                return
            }
            guard ownsVisit(id), !modelContext.hasChanges else { revokeVisit(); return }
            frozenDue = WritingDuePolicy.select(rows, mode: owner.mode, now: .now)
            if let previousTrack {
                useDueWords = previousTrack && previousDue.map { $0 == frozenDue } == true && frozenDue.count >= 2
            } else {
                useDueWords = frozenDue.count >= 2
            }
        } catch {
            guard ownsVisit(id) else { revokeVisit(); return }
            frozenDue = []
            dueRowsUnavailable = true
            useDueWords = false
        }
    }

    private let prompts: [WritingPrompt] = [
        WritingPrompt(
            id: "p_a2_weekend",
            level: "A2",
            title: "My Weekend Routine",
            promptText: "Describe what you usually do on weekends. Try to use past or present tense cleanly and include all target words.",
            targetWords: ["market", "friend", "tea"]
        ),
        WritingPrompt(
            id: "p_b1_study",
            level: "B1",
            title: "Learning Languages Offline",
            promptText: "Explain how daily reading, listening, and active writing help students build fluency faster.",
            targetWords: ["practice", "review", "confidence"]
        ),
        WritingPrompt(
            id: "p_ielts_edu",
            level: "IELTS",
            title: "Task 2: Teachers & Technology",
            promptText: "Some people believe digital tools will replace classroom teachers in the future. To what extent do you agree or disagree?",
            targetWords: ["replace", "guidance", "interaction"]
        ),
    ]

    private var activePrompt: WritingPrompt {
        prompts.first(where: { $0.level == selectedLevel }) ?? prompts[0]
    }

    var body: some View {
        // Keep lifecycle observers on a stable outer view. Switching between
        // studio and the suspended card must not count as leaving the screen.
        ZStack {
            if didCaptureOwner, let owner, owner == currentOwner, !owner.mode.languages.contains(.english) {
                NavigationStack {
                    VStack(spacing: 12) {
                        Text(AppLanguage.localized("Choose an English study language first."))
                            .font(.headline)
                            .multilineTextAlignment(.center)
                        Button(AppLanguage.localized("Close")) { revokeVisit(); dismiss() }
                    }
                    .padding()
                }
            } else if ownsMountedStore {
                studio
            } else if let ticket = visitLifecycle.resumeTicket, let owner, owner == currentOwner {
                NavigationStack {
                    VStack(spacing: 12) {
                        Text(AppLanguage.localized("Writing Studio")).font(.headline)
                        Button(AppLanguage.localized("Resume")) { resumeVisit(ticket) }
                            .buttonStyle(.adaptiveBorderedProminent)
                            .disabled(scenePhase != .active || UIApplication.shared.applicationState != .active)
                        Button(AppLanguage.localized("Close")) { revokeVisit(); dismiss() }
                    }
                    .padding()
                }
            } else {
                NavigationStack {
                    if didCaptureOwner {
                        VStack(spacing: 12) {
                            Text(AppLanguage.localized("Close this screen and try again."))
                                .multilineTextAlignment(.center)
                            Button(AppLanguage.localized("Close")) { revokeVisit(); dismiss() }
                        }
                        .padding()
                    } else {
                        ProgressView()
                    }
                }
            }
        }
        .onAppear {
            if !didCaptureOwner {
                didCaptureOwner = true
                owner = currentOwner
            }
            beginVisitIfEligible()
        }
        .onChange(of: currentOwner) { _, _ in
            if owner != currentOwner { revokeVisit() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            allowanceDate = .now
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { suspendVisit() }
            else { beginVisitIfEligible() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            suspendVisit()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            allowanceDate = .now
            beginVisitIfEligible()
        }
        .onDisappear { revokeVisit() }
    }

    private var studio: some View {
        let renderedVisit = visit
        let renderedCheck = currentCheck
        // Keep the original editable draft; only optional analysis and word
        // projections are unavailable while it exceeds the local ceiling.
        let boundedDraft = WritingStudioFeedbackAdmission.fitsDraftLimit(userText) ? userText : nil
        let renderedTimer = timer
        let editorAnchorID = "writing-editor-anchor"
        let renderedPromptScope = useDueWords ? "due:" + topic.rawValue : "prompt:" + activePrompt.id
        return NavigationStack {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if frozenDue.count >= 2 {
                        Picker("Writing task", selection: trackBinding(renderedVisit)) {
                            Text("Due words").tag(true)
                            Text("Prompt").tag(false)
                        }
                        .pickerStyle(.segmented)
                    }
                    if dueRowsUnavailable {
                        Text(AppLanguage.localized("Due words") + ": " +
                             AppLanguage.localized("Saved-word practice unavailable"))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                    if !useDueWords {
                        Picker("Level", selection: levelBinding(renderedVisit)) {
                            Text("A2").tag("A2")
                            Text("B1").tag("B1")
                            Text("IELTS").tag("IELTS")
                        }
                        .pickerStyle(.segmented)
                    }

                    if !dueWords.isEmpty {
                        AppCard(backgroundColor: AppTheme.accentSoft) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Label("Use Your Due Words (60s Sprint)", systemImage: "clock.arrow.circlepath")
                                        .font(.headline)
                                        .foregroundStyle(AppTheme.accent)
                                    Spacer()
                                    Button {
                                        toggleTimer(renderedVisit, generation: renderedTimer.generation, wasRunning: renderedTimer.running)
                                    } label: {
                                        Text(timer.running ? AppLanguage.localized("\(timer.displaySeconds)s · Stop") : (timer.displaySeconds > 0 && timer.displaySeconds < 60 ? AppLanguage.localized("Resume \(timer.displaySeconds)s") : AppLanguage.localized("Start 60s")))
                                            .font(.caption.monospacedDigit().bold())
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(timer.running ? Color.orange.opacity(0.2) : AppTheme.card, in: Capsule())
                                    }
                                    .buttonStyle(.adaptivePlain)
                                }

                                Text("Write one or two natural sentences using these stored words.")
                                    .font(.subheadline)
                                Picker("Topic", selection: topicBinding(renderedVisit)) {
                                    ForEach(WritingDueTopic.allCases, id: \.self) { value in
                                        Text(value.rawValue).tag(value)
                                    }
                                }
                                .pickerStyle(.segmented)

                                Text(AppLanguage.localized("Writing Studio highlights word matches, not correct usage."))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)

                                if let boundedDraft {
                                    let matched = dueWords.filter { WritingDuePolicy.containsStored($0, in: boundedDraft) }.count
                                    Text("Word matches: \(matched)/\(dueWords.count)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                FlowLayout(spacing: 6) {
                                    ForEach(dueWords, id: \.self) { word in
                                        let used = boundedDraft.map { WritingDuePolicy.containsStored(word, in: $0) } == true
                                        Text(word)
                                            .font(.caption.bold())
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(used ? AppTheme.accent.opacity(0.2) : AppTheme.card, in: Capsule())
                                            .foregroundStyle(used ? AppTheme.accent : AppTheme.textPrimary)
                                    }
                                }
                            }
                            .padding(14)
                        }
                    }

                    if !useDueWords {
                        AppCard {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(activePrompt.title)
                                    .font(.title3.bold())
                                Text(activePrompt.promptText)
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.textSecondary)

                                FlowLayout(spacing: 6) {
                                    ForEach(activePrompt.targetWords, id: \.self) { w in
                                        let used = boundedDraft.map { WritingDuePolicy.contains(w, in: $0) } == true
                                        Text(w)
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(used ? AppTheme.accent.opacity(0.18) : AppTheme.cardSubtle, in: Capsule())
                                            .foregroundStyle(used ? AppTheme.accent : AppTheme.textSecondary)
                                    }
                                }
                            }
                            .padding(14)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        TextEditor(text: draftBinding(renderedVisit))
                            .focused($editorFocused)
                            .frame(minHeight: 160)
                            .padding(8)
                            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.border))

                        HStack {
                            if let boundedDraft {
                                let words = WritingDuePolicy.tokens(boundedDraft).count
                                Text("Word count: \(words)")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                            } else {
                                Text(AppLanguage.localized("Please check a shorter passage."))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                            Spacer()
                            if useDueWords && timer.displaySeconds == 0 {
                                Text("Time up — submit whenever ready!")
                                    .font(.caption.bold())
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                    .id(editorAnchorID)

                    let remainingFeedback = settings.remaining(.writingFeedback, now: allowanceDate)
                    let allowanceUnavailable = settings.allowanceStorageUnavailable(.writingFeedback, now: allowanceDate)
                    if allowanceUnavailable {
                        Text(AppLanguage.localized("Today's check allowance is unavailable. Your draft remains editable."))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    } else if let remainingFeedback {
                        Text(AppLanguage.localized("Writing feedback checks left today: \(remainingFeedback)"))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    } else {
                        Text(AppLanguage.localized("Unlimited offline writing feedback"))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }

                    Button {
                        evaluateWriting(renderedCheck)
                    } label: {
                        HStack(spacing: 8) {
                            if isAnalyzing {
                                ProgressView().controlSize(.small)
                                    .accessibilityHidden(true)
                            }
                            Text(isAnalyzing
                                 ? AppLanguage.localized("Analyzing tokens & grammar offline…")
                                 : AppLanguage.localized("Check writing offline"))
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .controlSize(.large)
                    .disabled(allowanceUnavailable || isAnalyzing || !WritingStudioFeedbackAdmission.canEvaluate(
                        request: renderedCheck, current: currentCheck, completed: resultCheck,
                        remaining: remainingFeedback))

                    if remainingFeedback == 0, !allowanceUnavailable {
                        StudyUpgrade("Your daily writing feedback is used up. Keep drafting and reviewing, or unlock unlimited feedback.", hiddenMessage: AppLanguage.localized("Daily writing feedback limit reached. Keep drafting and try again tomorrow."))
                    }

                    if let issues = suggestions, let resultCheck,
                       resultCheck.admits(currentCheck, isCancelled: false) {
                        AppCard(backgroundColor: Color.blue.opacity(0.08)) {
                            VStack(alignment: .leading, spacing: 10) {
                                Label(AppLanguage.localized("Practice notes"), systemImage: "note.text")
                                    .font(.headline)
                                Text(AppLanguage.localized("These offline tips check a few patterns. Reread your draft to see whether each highlighted word fits what you meant."))
                                    .font(.subheadline)
                                if issues.isEmpty {
                                    Text(AppLanguage.localized("No common patterns were flagged. Your writing has not been graded."))
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }

                                ForEach(issues) { issue in
                                    Divider()
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("\"\(issue.snippet)\"")
                                            .font(.caption.bold())
                                            .foregroundStyle(.orange)
                                        Text(issue.localizedSuggestion)
                                            .font(.caption)
                                    }
                                }
                            }
                            .padding(16)
                        }
                    }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollAnchorOnKeyboard(proxy: proxy, id: editorAnchorID,
                scope: (renderedVisit?.uuidString ?? "") + ":" + renderedPromptScope,
                isActive: editorFocused, focusTrigger: editorFocused ? "focused" : nil,
                stillCurrent: {
                    ownsVisit(renderedVisit) && editorFocused &&
                        (useDueWords ? "due:" + topic.rawValue : "prompt:" + activePrompt.id) == renderedPromptScope
                })
            }
            .background(AppTheme.background)
            .navigationTitle("Writing Studio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { revokeVisit(); dismiss() }
                }
            }
        }
    }

    private func toggleTimer(_ expected: UUID?, generation: UUID, wasRunning: Bool) {
        guard ownsVisit(expected), useDueWords, frozenDue.count >= 2,
              timer.generation == generation, timer.running == wasRunning else { return }
        timerTask?.cancel()
        timerTask = nil
        let now = ProcessInfo.processInfo.systemUptime
        if timer.running {
            if !timer.pause(at: now) { revokeVisit() }
            return
        }
        guard timer.start(at: now) else { revokeVisit(); return }
        let active = timer.generation
        timerTask = Task { @MainActor in
            while ownsVisit(expected) && useDueWords && timer.generation == active &&
                  timer.running && !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
                guard !Task.isCancelled, ownsVisit(expected), useDueWords,
                      timer.generation == active, timer.running else { return }
                if !timer.update(at: ProcessInfo.processInfo.systemUptime) { revokeVisit(); return }
            }
        }
    }

    private func evaluateWriting(_ expected: WritingStudioCheck?) {
        allowanceDate = .now
        guard let expected, !isAnalyzing, WritingStudioFeedbackAdmission.canEvaluate(
            request: expected, current: currentCheck, completed: resultCheck,
            remaining: settings.remaining(.writingFeedback, now: allowanceDate)) else { return }
        timerTask?.cancel()
        timerTask = nil
        if timer.running && !timer.pause(at: ProcessInfo.processInfo.systemUptime) { revokeVisit(); return }

        let textSnapshot = String(decoding: expected.draft, as: UTF8.self)
        guard let checkID = analysisSlot.begin() else { return }
        suggestions = nil
        resultCheck = nil

        analysisTask = Task { @MainActor in
            // An edit before this task begins need not enqueue any work.
            guard !Task.isCancelled else {
                finishAnalysis(checkID)
                return
            }
            let result = await WritingAnalyzer.analyzeAsync(
                text: textSnapshot,
                // Preserve offline grammar-pattern advice. Presence is
                // checked by the exact tokens above, not by analyzer score.
                dueWords: [],
                targetWords: []
            )
            // An obsolete completion must not clear a newer request.
            guard finishAnalysis(checkID) else { return }
            allowanceDate = .now
            // No suspension between checking the exact owner/request, spending
            // the installed budget, and publishing the advisory result.
            guard WritingStudioFeedbackAdmission.acceptResult(request: expected, current: currentCheck,
                completed: resultCheck, isCancelled: Task.isCancelled, wordCount: result.wordCount,
                remaining: settings.remaining(.writingFeedback, now: allowanceDate),
                consume: { settings.consume(.writingFeedback, now: allowanceDate) }) else { return }
            suggestions = result.issues
            resultCheck = expected
        }
    }

    @discardableResult
    private func finishAnalysis(_ id: UUID) -> Bool {
        guard analysisSlot.finish(id) else { return false }
        analysisTask = nil
        return true
    }
}
