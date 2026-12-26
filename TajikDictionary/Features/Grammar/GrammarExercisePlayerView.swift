import SwiftData
import SwiftUI
import UIKit

private struct LoadedGrammarSession {
    let title: String
    let instruction: String
    let isTest: Bool
    let testScope: String
    let targetId: String
    let unitId: String
    let levelId: String
    let passMark: Double
    let keyPointsMd: String
    var remediationMd: String = ""
    var practiceStageIndex: Int = -1
    var itemTopicIds: [Int: String] = [:]
    var itemKeyPointsByTopic: [String: String] = [:]
    var fsrsMode: String = ""
    var fsrsTopicSnapshots: [String: GrammarExerciseCompletionStorage.TopicSnapshot] = [:]
    var round: GrammarExerciseRoundToken? = nil
    let items: [GrammarItem]
}

/// Error correction is an editable full-sentence task, never a choice list.
enum GrammarExerciseAnswerInput {
    // Same UTF-8 analysis admission as Sentence Check. This does not mutate,
    // truncate or reject an edit/marked IME string; the learner can shorten it.
    static let maxAnalysisBytes = 4000
    static let maxDiagnosticBytes = maxAnalysisBytes + 10 // " [certain]" / " [guessed]"

    private static func consume(_ text: String, remaining: inout Int) -> Bool {
        guard remaining >= 0 else { return false }
        // Do not materialize or walk an arbitrarily large pasted value.
        let count = text.utf8.prefix(remaining + 1).count
        guard count <= remaining else { return false }
        remaining -= count
        return true
    }

    static func fitsSubmitted(_ text: String) -> Bool {
        var remaining = maxAnalysisBytes
        return consume(text, remaining: &remaining)
    }

    static func fitsDiagnostic(_ text: String) -> Bool {
        var remaining = maxDiagnosticBytes
        return consume(text, remaining: &remaining)
    }

    static func fitsAnalysis(type: GrammarItemType, text: String, blanks: [String],
                             matches: [String: String]) -> Bool {
        var remaining = maxAnalysisBytes
        switch type {
        case .gapFill:
            // Includes exactly the separator used by buildSubmittedAnswer.
            for (index, blank) in blanks.enumerated() {
                if index > 0, !consume(" | ", remaining: &remaining) { return false }
                guard consume(blank, remaining: &remaining) else { return false }
            }
            return true
        case .match:
            // Order does not affect byte size. Avoid building the joined answer.
            for (index, pair) in matches.enumerated() {
                if index > 0, !consume("; ", remaining: &remaining) { return false }
                guard consume(pair.key, remaining: &remaining),
                      consume(" -> ", remaining: &remaining),
                      consume(pair.value, remaining: &remaining) else { return false }
            }
            return true
        default:
            return consume(text, remaining: &remaining)
        }
    }

    static func diagnosticActualText(submitted: String, confidence: String?) -> String? {
        guard fitsSubmitted(submitted) else { return nil }
        guard let confidence, !confidence.isEmpty else { return submitted }
        guard ["certain", "unsure", "guessed"].contains(confidence) else { return nil }
        let value = "\(submitted) [\(confidence)]"
        return fitsDiagnostic(value) ? value : nil
    }

    static func initialText(for item: GrammarItem) -> String {
        item.type == .errorCorrection ? item.prompt : ""
    }

    static func correctionReady(item: GrammarItem, input: String) -> Bool {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return item.type == .errorCorrection && !text.isEmpty &&
            text != item.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func orderWordsText(item: GrammarItem, selectedIndices: [Int]) -> String? {
        guard item.type == .orderWords, Set(selectedIndices).count == selectedIndices.count,
              selectedIndices.allSatisfy({ item.tokens.indices.contains($0) }) else { return nil }
        return GrammarGrader.orderWordsDisplay(selectedIndices.map { item.tokens[$0] }.joined(separator: " "))
    }

    static func orderWordsComplete(item: GrammarItem, selectedIndices: [Int]) -> Bool {
        item.type == .orderWords && !item.tokens.isEmpty &&
            selectedIndices.count == item.tokens.count &&
            Set(selectedIndices) == Set(item.tokens.indices)
    }
}

/// No evidence for a modality is not a score of 0.5.
enum GrammarExerciseMastery {
    static func ratio(indices: [Int], grades: [Int: Bool]) -> Double? {
        guard !indices.isEmpty, indices.allSatisfy({ grades[$0] != nil }) else { return nil }
        return Double(indices.filter { grades[$0] == true }.count) / Double(indices.count)
    }
    static func practice(_ prior: Double, _ evidence: Double?) -> Double {
        guard let evidence else { return prior }
        return max(prior, min(0.75, evidence * 0.75))
    }
    static func review(_ prior: Double, _ evidence: Double?) -> Double {
        guard let evidence else { return prior }
        return min(1.0, (prior + evidence) * 0.5)
    }
    static func test(_ prior: Double, _ evidence: Double?) -> Double {
        guard let evidence else { return prior }
        return max(prior, evidence)
    }
}

enum GrammarExerciseCompletionStorage {
    enum Failure: Error { case unavailable, ambiguous, unconfirmed }
    typealias Readback = @MainActor (ModelContext) throws -> Bool

    @MainActor
    static func commit(in container: ModelContainer, current: () -> Bool,
                       change: (ModelContext) throws -> [Readback]) throws {
        guard current() else { throw Failure.unavailable }
        let writer = ModelContext(container)
        writer.autosaveEnabled = false
        let checks: [Readback]
        do {
            checks = try change(writer)
            guard !checks.isEmpty, current() else { throw Failure.unavailable }
            try writer.save()
        } catch {
            writer.rollback()
            throw error
        }
        let reader = ModelContext(container)
        for check in checks {
            guard current(), try check(reader) else { throw Failure.unconfirmed }
        }
        guard current() else { throw Failure.unconfirmed }
    }

    @MainActor
    static func topic(in context: ModelContext, id: String, unit: String, level: String,
                      requireExisting: Bool) throws -> GrammarTopicProgressRecord {
        guard !id.isEmpty else { throw Failure.unavailable }
        var d = FetchDescriptor<GrammarTopicProgressRecord>(predicate: #Predicate { $0.topicId == id })
        d.fetchLimit = 2
        let rows = try context.fetch(d)
        guard rows.count <= 1 else { throw Failure.ambiguous }
        if let record = rows.first {
            guard record.topicId.utf8.elementsEqual(id.utf8), record.unitId.utf8.elementsEqual(unit.utf8),
                  record.levelId.utf8.elementsEqual(level.utf8) else { throw Failure.ambiguous }
            return record
        }
        guard !requireExisting else { throw Failure.unavailable }
        let record = GrammarTopicProgressRecord(topicId: id, unitId: unit, levelId: level)
        context.insert(record)
        return record
    }

    struct TopicSnapshot: Equatable {
        let id: String, unit: String, level: String
        let mask: Int, best: Int, reps: Int, lapses: Int
        let passed: Bool, testedOut: Bool
        let receptive: Double, productive: Double, stability: Double, difficulty: Double
        let reviewed: Date?, next: Date?, updated: Date
        let weak: String
        @MainActor init(_ r: GrammarTopicProgressRecord) {
            id = r.topicId; unit = r.unitId; level = r.levelId
            mask = r.lessonStageMask; best = r.bestScorePct; reps = r.repetitions; lapses = r.lapses
            passed = r.passed; testedOut = r.testedOut
            receptive = r.receptiveMastery; productive = r.productiveMastery
            stability = r.stabilityDays; difficulty = r.difficulty
            reviewed = r.lastReviewedAt; next = r.nextReviewAt; updated = r.updatedAt
            weak = r.weakTargetsJson
        }
    }

    @MainActor
    static func currentDue(_ captured: TopicSnapshot, record: GrammarTopicProgressRecord, now: Date) -> Bool {
        guard let due = record.nextReviewAt, due <= now else { return false }
        return captured == TopicSnapshot(record)
    }

    @MainActor
    static func verifyTopic(_ record: GrammarTopicProgressRecord) -> Readback {
        let expected = TopicSnapshot(record)
        let id = expected.id
        return { reader in
            var d = FetchDescriptor<GrammarTopicProgressRecord>(predicate: #Predicate { $0.topicId == id })
            d.fetchLimit = 2
            let rows = try reader.fetch(d)
            guard rows.count == 1, let row = rows.first,
                  row.topicId.utf8.elementsEqual(expected.id.utf8),
                  row.unitId.utf8.elementsEqual(expected.unit.utf8),
                  row.levelId.utf8.elementsEqual(expected.level.utf8) else { return false }
            return TopicSnapshot(row) == expected
        }
    }

    /// Same day/XP/round rule as the old Settings wrapper, in the same
    /// completion transaction and with a positive persistent readback.
    @MainActor
    static func addDailyXP(_ xp: Int, now: Date, context: ModelContext) throws -> Readback {
        guard xp >= 0 else { throw Failure.unavailable }
        let key = WordGameEngine.dateKey(for: now)
        var d = FetchDescriptor<DailyStudyLog>(predicate: #Predicate { $0.dateKey == key })
        d.fetchLimit = 2
        let rows = try context.fetch(d)
        guard rows.count <= 1 else { throw Failure.ambiguous }
        let row = rows.first ?? DailyStudyLog(dateKey: key)
        if rows.isEmpty { context.insert(row) }
        let total = row.xpEarned.addingReportingOverflow(xp)
        let rounds = row.roundsCompleted.addingReportingOverflow(1)
        guard !total.overflow, !rounds.overflow else { throw Failure.unavailable }
        row.xpEarned = total.partialValue
        row.roundsCompleted = rounds.partialValue
        let expected = [row.wordsReviewed, row.wordsLearned, row.xpEarned, row.roundsCompleted,
                        row.studySeconds, row.correctReviews]
        return { reader in
            let result = try reader.fetch(d)
            guard result.count == 1, let r = result.first else { return false }
            return [r.wordsReviewed, r.wordsLearned, r.xpEarned, r.roundsCompleted,
                    r.studySeconds, r.correctReviews] == expected
        }
    }
}

private struct GrammarMistakeDraft {
    let id: String
    let category: String
    let source: String
    let itemId: String
    let sessionId: String
    let expectedText: String
    let actualText: String
}

struct GrammarExerciseRouteKey: Equatable {
    let scope: String
    let target: String
    let repository: ObjectIdentifier
}

struct GrammarExerciseRoundToken: Equatable {
    let route: GrammarExerciseRouteKey
    let seed: Int
    let id: UUID
}

/// Only minted after the practice writer and readback have returned true.
/// This is educational completion, never a mastery result or write permit.
struct GrammarPracticeCompletionReceipt: Equatable {
    let parentPresentationID: UUID
    let round: GrammarExerciseRoundToken
    let childVisit: UUID
    let owner: WordGameLaunchOrigin
    let topicID: String
    let unitID: String
    let levelID: String
    let stageIndex: Int
}

/// One local coach attempt is authorized by an exact round, visit, input and
/// language revision. Matching text alone cannot revive an earlier request.
struct GrammarCoachRequest {
    let id: UUID
    let round: GrammarExerciseRoundToken
    let visit: UUID
    let index: Int
    let inputRevision: UUID
    let text: String
    let language: String

    func matches(activeID: UUID?, round: GrammarExerciseRoundToken?, visit: UUID, index: Int,
                 inputRevision: UUID, text: String, language: String, entitled: Bool) -> Bool {
        entitled && activeID == id && round == self.round && visit == self.visit && index == self.index &&
            inputRevision == self.inputRevision && text.utf8.elementsEqual(self.text.utf8) &&
            language.utf8.elementsEqual(self.language.utf8)
    }
}

/// Prevent SwiftUI task/reappearance reruns from reopening an accepted or
/// uncertain round. Retiring a token does not make its seed reusable.
struct GrammarExerciseLoadAdmission {
    private var latchedRoute: GrammarExerciseRouteKey?
    private var consumedSeed: Int?
    private(set) var current: GrammarExerciseRoundToken?

    mutating func consume(_ seed: Int, route: GrammarExerciseRouteKey) -> GrammarExerciseRoundToken? {
        guard seed >= 0, current == nil, latchedRoute == nil || latchedRoute == route,
              consumedSeed.map({ seed > $0 }) ?? true else { return nil }
        latchedRoute = route
        consumedSeed = seed
        let token = GrammarExerciseRoundToken(route: route, seed: seed, id: UUID())
        current = token
        return token
    }

    func matchesRoute(_ route: GrammarExerciseRouteKey) -> Bool {
        latchedRoute == nil || latchedRoute == route
    }

    func admits(_ token: GrammarExerciseRoundToken, route: GrammarExerciseRouteKey, seed: Int,
                renderedVisit: UUID, currentVisit: UUID,
                renderedIndex: Int?, currentIndex: Int) -> Bool {
        current == token && token.route == route && token.seed == seed &&
            renderedVisit == currentVisit && (renderedIndex == nil || renderedIndex == currentIndex)
    }

    mutating func retire(_ token: GrammarExerciseRoundToken) -> Bool {
        guard current == token else { return false }
        current = nil
        return true
    }
}

@MainActor
struct GrammarExercisePlayerView: View {
    let repository: GrammarRepository
    let scopeType: String
    let targetId: String
    var masteryParentPresentationID: UUID? = nil
    var masteryAvailable: (@MainActor (GrammarPracticeCompletionReceipt) -> Bool)? = nil
    var onTakeMasteryTest: (@MainActor (GrammarPracticeCompletionReceipt) -> Bool)? = nil

    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Environment(\.scenePhase) private var scenePhase

    @State private var shuffleSeed = 0
    @State private var loadAdmission = GrammarExerciseLoadAdmission()
    @State private var session: LoadedGrammarSession?
    @State private var visitID = UUID()
    @State private var currentIndex = 0
    @State private var textAnswer = ""
    @State private var blankAnswers: [String] = []
    @State private var activeBlankIndex = 0
    @State private var focusedBlankIndex: Int?
    @State private var orderedIndices: [Int] = []
    @State private var selectedLeft: String?
    @State private var matchedPairs: [String: String] = [:]
    @State private var rubricChecks: [Int: Bool] = [:]
    @State private var showModelAnswer = false
    @State private var coachResponse: AiAssistantResponse?
    @State private var coachLoading = false
    @State private var coachInputRevision = UUID()
    @State private var coachAttempt: GrammarCoachRequest?
    @State private var coachTask: Task<Void, Never>?
    @State private var hintTier = 0
    @State private var lastGrade: GrammarGradeResult?
    @State private var gradedItems: [Int: Bool] = [:]
    @State private var missedByIndex: [Int: String] = [:]
    @State private var appealedIndices: Set<Int> = []
    @State private var confidenceByIndex: [Int: String] = [:]
    @State private var submittedByIndex: [Int: String] = [:]
    @State private var finished = false
    @State private var mountedOwner: WordGameLaunchOrigin?
    @State private var ownerLatched = false
    @State private var visible = false
    @State private var completionAttempted = false
    @State private var completionError = false
    @State private var confirmedPracticeCompletion: GrammarPracticeCompletionReceipt?
    @State private var pendingMistakes: [GrammarMistakeDraft] = []
    @State private var remediationTopic: GrammarTopicLaunch?


    private var navTitle: String {
        guard let session else { return AppLanguage.localized("Grammar Practice") }
        if session.fsrsMode == "interleaved" {
            return AppLanguage.localized("Interleaved FSRS Grammar Review")
        }
        if session.fsrsMode == "single" {
            return String(format: AppLanguage.localized("FSRS Review · %@"), session.title)
        }
        return session.title
    }

    private func friendlyTypeLabel(_ type: GrammarItemType) -> String {
        switch type {
        case .mcq: return AppLanguage.localized("Multiple Choice")
        case .trueFalse: return AppLanguage.localized("True / False")
        case .match: return AppLanguage.localized("Match Pairs")
        case .gapFill: return AppLanguage.localized("Fill in the Blank")
        case .transform: return AppLanguage.localized("Rewrite")
        case .orderWords: return AppLanguage.localized("Word Order")
        case .errorCorrection: return AppLanguage.localized("Error Correction")
        case .freeWrite: return AppLanguage.localized("Free Writing")
        }
    }

    private func analysisFits(_ item: GrammarItem) -> Bool {
        GrammarExerciseAnswerInput.fitsAnalysis(type: item.type, text: textAnswer,
            blanks: blankAnswers, matches: matchedPairs)
    }

    private func canCheckAnswer(_ item: GrammarItem) -> Bool {
        guard analysisFits(item) else { return false }
        switch item.type {
        case .freeWrite:
            return textAnswer.split(whereSeparator: { $0.isWhitespace }).count >= max(1, item.minWords)
        case .gapFill: return blankAnswers.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        case .match: return matchedPairs.count == item.pairs.count && !item.pairs.isEmpty
        case .errorCorrection: return GrammarExerciseAnswerInput.correctionReady(item: item, input: textAnswer)
        case .orderWords: return GrammarExerciseAnswerInput.orderWordsComplete(item: item, selectedIndices: orderedIndices)
        default: return !textAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    @MainActor
    private func sessionOwnerCurrent() -> Bool {
        visible && scenePhase == .active && UIApplication.shared.applicationState == .active &&
            settings.studyMode.supportsEnglishPractice &&
            mountedOwner?.isCurrent(settings: settings, context: modelContext, origin: mountedOrigin) == true
    }

    private var routeKey: GrammarExerciseRouteKey {
        .init(scope: scopeType, target: targetId, repository: ObjectIdentifier(repository))
    }

    private func finishEntitled(_ session: LoadedGrammarSession, visit: UUID, index: Int? = nil) -> Bool {
        guard let token = session.round, self.session?.round == token,
              loadAdmission.admits(token, route: routeKey, seed: shuffleSeed,
                  renderedVisit: visit, currentVisit: visitID, renderedIndex: index, currentIndex: currentIndex),
              remediationTopic == nil else { return false }
        return sessionOwnerCurrent() && !settings.studyPlan.requiresUpgrade(scope: scopeType,
            hasWriting: session.items.contains { $0.type == .freeWrite })
    }

    private func questionCurrent(_ session: LoadedGrammarSession, visit: UUID, index: Int) -> Bool {
        finishEntitled(session, visit: visit, index: index) && !finished && !completionAttempted &&
            session.items.indices.contains(index)
    }

    private var coachEntitled: Bool {
        !settings.studyPlan.requiresUpgrade(scope: scopeType,
            hasWriting: session?.items.contains { $0.type == .freeWrite } == true)
    }

    private func coachCurrent(_ request: GrammarCoachRequest, session: LoadedGrammarSession) -> Bool {
        guard GrammarExerciseAnswerInput.fitsSubmitted(request.text),
              GrammarExerciseAnswerInput.fitsSubmitted(textAnswer) else { return false }
        return request.matches(activeID: coachAttempt?.id, round: self.session?.round,
            visit: visitID, index: currentIndex, inputRevision: coachInputRevision,
            text: textAnswer, language: settings.appLanguage.rawValue,
            entitled: questionCurrent(session, visit: request.visit, index: request.index) && coachEntitled)
    }

    private func retireCoach() {
        coachTask?.cancel()
        coachTask = nil
        coachAttempt = nil
        coachResponse = nil
        coachLoading = false
        coachInputRevision = UUID()
    }

    private func editCoachText(_ value: String) {
        guard !textAnswer.utf8.elementsEqual(value.utf8) else { return }
        retireCoach() // The A→B→A sequence has two fresh input revisions.
        textAnswer = value
    }

    private func loadRequestedSession() {
        guard sessionOwnerCurrent(), let token = loadAdmission.consume(shuffleSeed, route: routeKey) else { return }
        loadSession(round: token)
    }

    private func beginNewRound(retiring token: GrammarExerciseRoundToken, visit: UUID) {
        guard sessionOwnerCurrent(),
              loadAdmission.admits(token, route: routeKey, seed: shuffleSeed,
                  renderedVisit: visit, currentVisit: visitID, renderedIndex: nil, currentIndex: currentIndex),
              !completionError, shuffleSeed < Int.max, loadAdmission.retire(token) else { return }
        // Retire synchronously before SwiftUI processes the next .task. Old
        // Check/Finish/Retake closures can no longer use this view's state.
        retireCoach()
        confirmedPracticeCompletion = nil
        session = nil
        visitID = UUID()
        shuffleSeed += 1
    }

    private func closeVisit(_ renderedVisit: UUID, route: GrammarExerciseRouteKey) {
        guard renderedVisit == visitID, route == routeKey, visible,
              scenePhase == .active, UIApplication.shared.applicationState == .active else { return }
        if let token = loadAdmission.current { _ = loadAdmission.retire(token) }
        retireCoach()
        confirmedPracticeCompletion = nil
        session = nil
        visible = false
        visitID = UUID()
        dismiss()
    }

    var body: some View {
        let renderedVisit = visitID
        let renderedRoute = routeKey
        return NavigationStack {
            Group {
                if !settings.studyMode.supportsEnglishPractice {
                    ContentUnavailableView("English grammar only", systemImage: "text.book.closed",
                                           description: Text("Russian grammar exercises are not available yet."))
                } else if settings.studyPlan.requiresUpgrade(
                    scope: scopeType, hasWriting: session?.items.contains { $0.type == .freeWrite } == true
                ) {
                    StudyUpgrade("Free Writing").padding()
                } else if completionError || !loadAdmission.matchesRoute(routeKey) ||
                    (ownerLatched && mountedOwner?.isCurrent(settings: settings, context: modelContext, origin: mountedOrigin) != true) {
                    ContentUnavailableView(AppLanguage.localized("Could not confirm saved practice. Close and reopen the round."),
                        systemImage: "exclamationmark.triangle")
                } else if let session, let token = session.round, loadAdmission.current == token,
                          token.route == routeKey, token.seed == shuffleSeed, !session.items.isEmpty {
                    if finished {
                        summaryView(session: session)
                    } else {
                        exerciseView(session: session)
                    }
                } else if ownerLatched {
                    VStack(spacing: 12) {
                        Text(AppLanguage.localized("Could not load this practice round"))
                        if let token = loadAdmission.current, !completionAttempted {
                            Button(AppLanguage.localized("Retry lesson")) {
                                guard session == nil || session?.items.isEmpty == true else { return }
                                beginNewRound(retiring: token, visit: renderedVisit)
                            }
                            .buttonStyle(.adaptiveBordered)
                        }
                    }
                } else {
                    ProgressView(AppLanguage.localized("Loading exercises…"))
                }
            }
            .background(AppTheme.background)
            .navigationTitle(navTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.localized("Close")) { closeVisit(renderedVisit, route: renderedRoute) }
                }
            }
            .onAppear {
                if !visible { visitID = UUID(); retireCoach() }
                visible = true
                if !ownerLatched {
                    ownerLatched = true
                    mountedOwner = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: mountedOrigin)
                }
                loadRequestedSession()
            }
            .onDisappear {
                visible = false
                visitID = UUID()
                retireCoach()
            }
            .task(id: shuffleSeed) {
                if !ownerLatched {
                    ownerLatched = true
                    mountedOwner = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: mountedOrigin)
                }
                loadRequestedSession()
            }
            .onChange(of: scenePhase) { _, phase in
                visitID = UUID()
                retireCoach()
                if phase == .active { loadRequestedSession() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                retireCoach()
            }
            .onChange(of: settings.appLanguage) { _, _ in retireCoach() }
            .onChange(of: settings.practiceSessionID) { _, _ in retireCoach() }
            .onChange(of: settings.activeProfileId) { _, _ in retireCoach() }
            .onChange(of: routeKey) { _, _ in retireCoach() }
            .onChange(of: coachEntitled) { _, _ in retireCoach() }
            .sheet(item: $remediationTopic, onDismiss: { visitID = UUID() }) { launch in
                NavigationStack {
                    if session?.round == launch.round, loadAdmission.current == launch.round,
                       launch.round.route == routeKey, launch.round.seed == shuffleSeed,
                       mountedOwner?.isCurrent(settings: settings, context: modelContext, origin: mountedOrigin) == true {
                        GrammarTopicLessonView(
                            topicId: launch.topicId,
                            repository: repository,
                            initialStep: launch.step
                        )
                        .environment(\.inlineAdScope, nil)
                    } else {
                        VStack {
                            ContentUnavailableView(AppLanguage.localized("Could not load this practice round"),
                                systemImage: "exclamationmark.triangle")
                            Button(AppLanguage.localized("Close")) { remediationTopic = nil }
                                .buttonStyle(.adaptiveBordered)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func exerciseView(session: LoadedGrammarSession) -> some View {
        let renderedIndex = currentIndex
        let renderedVisit = visitID
        let item = session.items[renderedIndex]
        let activeTopicId = session.itemTopicIds[renderedIndex] ?? session.targetId
        let activeKeyPointsMd = (session.itemKeyPointsByTopic[activeTopicId]?.isEmpty == false)
            ? (session.itemKeyPointsByTopic[activeTopicId] ?? "")
            : session.keyPointsMd
        let shownInstruction: String = {
            if session.fsrsMode == "interleaved" {
                return AppLanguage.localized("Mixed due topics — practice discriminating rules across earlier lessons.")
            }
            if session.fsrsMode == "single" {
                return AppLanguage.localized("Refresh key points and answer rotating practice items.")
            }
            return session.instruction
        }()

        let inputAnchorID = "grammar-input-anchor"
        let hasTypingInput: Bool = {
            switch item.type {
            case .gapFill, .errorCorrection, .transform, .freeWrite: return true
            default: return false
            }
        }()

        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(String(format: AppLanguage.localized("Item %d of %d"), currentIndex + 1, session.items.count))
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Text(
                        session.fsrsMode == "interleaved"
                            ? String(format: AppLanguage.localized("Topic: %@"), activeTopicId)
                            : friendlyTypeLabel(item.type)
                    )
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(AppTheme.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(AppTheme.accentSoft, in: Capsule())
                }
                ProgressView(value: Double(currentIndex + 1), total: Double(session.items.count))

                if !shownInstruction.isEmpty {
                    Text(shownInstruction)
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }

                if !activeKeyPointsMd.isEmpty && (session.fsrsMode == "interleaved" || currentIndex == 0) {
                    AppCard(backgroundColor: AppTheme.accentSoft.opacity(0.35)) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(AppLanguage.localized("FSRS Key Points Refresher")).font(.caption.weight(.bold))
                            GrammarMarkdownSectionView(markdown: activeKeyPointsMd)
                        }
                        .padding(12)
                    }
                }

                AppCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(item.prompt).font(.headline)
                        if let cue = item.cue, !cue.isEmpty {
                            Text(String(format: AppLanguage.localized("Cue: %@"), cue))
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 8))
                        }

                        itemInputView(item: item, session: session, renderedVisit: renderedVisit,
                            renderedIndex: renderedIndex, activeTopicId: activeTopicId, activeKeyPointsMd: activeKeyPointsMd)
                            .id(renderedVisit.uuidString + ":" + String(renderedIndex))

                        if lastGrade == nil && !analysisFits(item) {
                            Text(AppLanguage.localized("Please check a shorter passage."))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.error)
                        }

                        if lastGrade == nil && item.type.isAutoGraded {
                            let selectedConf = confidenceByIndex[currentIndex]
                            HStack(spacing: 6) {
                                Text(AppLanguage.localized("Confidence:"))
                                    .font(.caption2)
                                    .foregroundStyle(AppTheme.textSecondary)
                                ForEach([
                                    ("certain", AppLanguage.localized("Certain")),
                                    ("unsure", AppLanguage.localized("Unsure")),
                                    ("guessed", AppLanguage.localized("Guessed")),
                                ], id: \.0) { key, label in
                                    let selected = selectedConf == key
                                    Button(label) {
                                        guard questionCurrent(session, visit: renderedVisit, index: renderedIndex), lastGrade == nil else { return }
                                        if selected {
                                            confidenceByIndex.removeValue(forKey: currentIndex)
                                        } else {
                                            confidenceByIndex[currentIndex] = key
                                        }
                                    }
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(selected ? AppTheme.onAccentSoft : AppTheme.textSecondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(selected ? AppTheme.accentSoft : AppTheme.cardSubtle, in: Capsule())
                                    .buttonStyle(.adaptivePlain)
                                }
                                Spacer(minLength: 0)
                            }
                        }

                        if hintTier > 0 {
                            Text(String(format: AppLanguage.localized("Hint %d: %@"), hintTier, GrammarGrader.hint(item: item, tier: hintTier, localizedPresentation: true)))
                                .font(.caption)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 10))
                        }

                        if let res = lastGrade {
                            let currentConf = confidenceByIndex[currentIndex]
                            let accepted = res.isCorrect
                            VStack(alignment: .leading, spacing: 6) {
                                Label(
                                    accepted
                                        ? AppLanguage.localized("Correct!")
                                        : String(format: AppLanguage.localized("Expected: %@"), res.expectedDisplay),
                                    systemImage: accepted ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
                                )
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(accepted ? AppTheme.success : AppTheme.error)
                                if item.type == .errorCorrection, let err = item.error, !err.isEmpty {
                                    Text(String(format: AppLanguage.localized("Target error word: \"%@\""), err))
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                if let fb = res.feedback, !fb.isEmpty {
                                    Text(fb).font(.caption)
                                }
                                if res.isCorrect && currentConf == "guessed" {
                                    Text(AppLanguage.localized("Guessed"))
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.accent)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(
                                (accepted ? AppTheme.success : AppTheme.error).opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 12)
                            )
                        }

                        HStack(spacing: 10) {
                            if lastGrade == nil && hintTier < 2 {
                                Button(hintTier == 0 ? AppLanguage.localized("Hint") : AppLanguage.localized("More help")) {
                                    guard questionCurrent(session, visit: renderedVisit, index: renderedIndex), lastGrade == nil, hintTier < 2 else { return }
                                    hintTier += 1
                                }
                                .buttonStyle(.adaptiveBordered)
                            }

                            if lastGrade == nil {
                                Button(item.type == .freeWrite ? AppLanguage.localized("Self-Check") : AppLanguage.localized("Check")) {
                                    guard questionCurrent(session, visit: renderedVisit, index: renderedIndex),
                                          lastGrade == nil, canCheckAnswer(item) else { return }
                                    let submitted = buildSubmittedAnswer(for: item)
                                    guard GrammarExerciseAnswerInput.fitsSubmitted(submitted) else { return }
                                    if coachLoading { retireCoach() }
                                    submittedByIndex[currentIndex] = submitted
                                    let res = GrammarGrader.grade(
                                        item: item,
                                        textInput: item.type == .orderWords ? submitted : textAnswer,
                                        blankInputs: blankAnswers,
                                        pairInputs: matchedPairs.map { ($0.key, $0.value) }
                                    )
                                    lastGrade = res
                                    if item.type.isAutoGraded {
                                        gradedItems[currentIndex] = res.isCorrect
                                        if !res.isCorrect {
                                            missedByIndex[currentIndex] = item.targets ?? activeTopicId
                                        }
                                    }
                                }
                                .buttonStyle(.adaptiveBorderedProminent)
                                .frame(maxWidth: .infinity)
                                .disabled(!canCheckAnswer(item))
                            } else {
                                Button(currentIndex + 1 < session.items.count ? AppLanguage.localized("Next") : AppLanguage.localized("Finish")) {
                                    guard questionCurrent(session, visit: renderedVisit, index: renderedIndex),
                                          lastGrade != nil, let token = session.round else { return }
                                    let sessionId = token.id.uuidString
                                    let finalWrong = item.type.isAutoGraded &&
                                        (lastGrade?.isCorrect == false) &&
                                        !appealedIndices.contains(currentIndex)
                                    if finalWrong {
                                        let conf = confidenceByIndex[currentIndex]
                                        let submitted = submittedByIndex[currentIndex] ?? ""
                                        guard let actualText = GrammarExerciseAnswerInput.diagnosticActualText(
                                            submitted: submitted, confidence: conf) else { return }
                                        pendingMistakes.append(GrammarMistakeDraft(
                                            id: "\(sessionId):\(currentIndex)",
                                            category: "grammar:\(session.testScope):\(item.targets ?? activeTopicId)",
                                            source: session.testScope,
                                            itemId: item.id,
                                            sessionId: sessionId,
                                            expectedText: lastGrade?.expectedDisplay ?? "",
                                            actualText: actualText
                                        ))
                                    }
                                    if currentIndex + 1 < session.items.count {
                                        currentIndex += 1
                                        resetItemState(for: session.items[currentIndex])
                                    } else {
                                        completionAttempted = true
                                        if persistCompletion(session: session, visit: renderedVisit, index: renderedIndex),
                                           finishEntitled(session, visit: renderedVisit, index: renderedIndex) {
                                            if session.testScope == "practice", !session.isTest,
                                               let parentID = masteryParentPresentationID, let owner = mountedOwner,
                                               (0...3).contains(session.practiceStageIndex) {
                                                confirmedPracticeCompletion = .init(parentPresentationID: parentID,
                                                    round: token, childVisit: renderedVisit, owner: owner,
                                                    topicID: session.targetId, unitID: session.unitId, levelID: session.levelId,
                                                    stageIndex: session.practiceStageIndex)
                                            }
                                            finished = true
                                        } else {
                                            completionError = true // never auto-retry an uncertain commit
                                        }
                                    }
                                }
                                .buttonStyle(.adaptiveBorderedProminent)
                                .frame(maxWidth: .infinity)
                                .disabled(!canCheckAnswer(item))
                            }
                        }
                    }
                    .padding(16)
                }
                Color.clear
                    .frame(height: 1)
                    .id(inputAnchorID)
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollAnchorOnKeyboard(proxy: proxy, id: inputAnchorID, isActive: hasTypingInput && lastGrade == nil)
        .onChange(of: focusedBlankIndex) { _, focused in
            guard focused != nil, hasTypingInput, lastGrade == nil else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                withAnimation(.easeOut(duration: 0.22)) {
                    proxy.scrollTo(inputAnchorID, anchor: .bottom)
                }
            }
        }
        }
    }

    @ViewBuilder
    private func itemInputView(
        item: GrammarItem,
        session: LoadedGrammarSession,
        renderedVisit: UUID,
        renderedIndex: Int,
        activeTopicId: String,
        activeKeyPointsMd: String
    ) -> some View {
        let canEdit = { questionCurrent(session, visit: renderedVisit, index: renderedIndex) && lastGrade == nil }
        switch item.type {
        case .mcq:
            VStack(spacing: 8) {
                ForEach(item.options, id: \.self) { option in
                    Button {
                        if canEdit() { textAnswer = option }
                    } label: {
                        HStack {
                            Text(option).foregroundStyle(AppTheme.textPrimary)
                            Spacer()
                            if textAnswer == option {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(AppTheme.accent)
                            }
                        }
                        .padding(12)
                        .background(
                            textAnswer == option ? AppTheme.accentSoft : AppTheme.cardSubtle,
                            in: RoundedRectangle(cornerRadius: 12)
                        )
                    }
                    .buttonStyle(.adaptivePlain)
                }
            }

        case .trueFalse:
            HStack(spacing: 10) {
                ForEach([(AppLanguage.localized("True"), "true"), (AppLanguage.localized("False"), "false")], id: \.1) { label, val in
                    let selected = textAnswer == val
                    Button {
                        if canEdit() { textAnswer = val }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected ? AppTheme.accent : AppTheme.textSecondary)
                            Text(label)
                                .font(.subheadline.weight(selected ? .bold : .medium))
                                .foregroundStyle(AppTheme.textPrimary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(selected ? AppTheme.accentSoft : AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(selected ? AppTheme.accent : Color.clear, lineWidth: 1.5)
                        )
                    }
                    .buttonStyle(.adaptivePlain)
                }
            }

        case .match:
            VStack(alignment: .leading, spacing: 10) {
                Text(AppLanguage.localized("Tap a left item, then tap its matching right item:"))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                WrappingHStack(spacing: 8) {
                    ForEach(item.pairs, id: \.left) { pair in
                        let matched = matchedPairs[pair.left]
                        let isSelected = selectedLeft == pair.left
                        Button {
                            guard canEdit() else { return }
                            if matched != nil {
                                matchedPairs.removeValue(forKey: pair.left)
                            } else {
                                selectedLeft = isSelected ? nil : pair.left
                            }
                        } label: {
                            Text(matched != nil ? "\(pair.left) → \(matched!)" : pair.left)
                                .font(.subheadline.weight(isSelected || matched != nil ? .semibold : .regular))
                                .foregroundStyle(isSelected ? AppTheme.onAccentSoft : AppTheme.textPrimary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    matched != nil ? AppTheme.success.opacity(0.16)
                                    : (isSelected ? AppTheme.accentSoft : AppTheme.cardSubtle),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(isSelected ? AppTheme.accent : Color.clear, lineWidth: 1.5)
                                )
                        }
                        .buttonStyle(.adaptivePlain)
                    }
                }
                Divider()
                WrappingHStack(spacing: 8) {
                    ForEach(item.pairs.map(\.right).sorted(), id: \.self) { right in
                        let used = matchedPairs.values.contains(right)
                        Button(right) {
                            guard canEdit(), let left = selectedLeft, !matchedPairs.values.contains(right) else { return }
                            matchedPairs[left] = right
                            selectedLeft = nil
                        }
                        .buttonStyle(.adaptiveBordered)
                        .disabled(used || selectedLeft == nil || lastGrade != nil)
                        .opacity(used ? 0.45 : 1.0)
                    }
                }
            }

        case .gapFill:
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(item.blanks.indices), id: \.self) { idx in
                    NoSuggestionsTextField(placeholder: String(format: AppLanguage.localized("Blank %d"), idx + 1), text: Binding(
                        get: { idx < blankAnswers.count ? blankAnswers[idx] : "" },
                        set: { val in
                            if canEdit() && idx < blankAnswers.count {
                                blankAnswers[idx] = val
                            }
                        }
                    ), isEnabled: canEdit(), returnKeyType: .done,
                       focus: Binding(get: { focusedBlankIndex == idx }, set: { active in
                           guard canEdit() else { return }
                           if active { focusedBlankIndex = idx }
                           else if focusedBlankIndex == idx { focusedBlankIndex = nil }
                       }), dismissOnReturn: true, allowEmptyReturn: true)
                    .onChange(of: focusedBlankIndex) { _, newVal in
                        if canEdit(), let newVal { activeBlankIndex = newVal }
                    }
                }
                apostropheChips { ch in
                    if canEdit() && !blankAnswers.isEmpty {
                        let targetIdx = min(max(0, focusedBlankIndex ?? activeBlankIndex), blankAnswers.count - 1)
                        blankAnswers[targetIdx] += ch
                    }
                }
            }

        case .errorCorrection:
            VStack(alignment: .leading, spacing: 8) {
                Text(AppLanguage.localized("Edit the sentence below and submit the entire corrected sentence."))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.textPrimary)
                NoSuggestionsAssessmentEditor(text: Binding(
                    get: { textAnswer }, set: { if canEdit() { textAnswer = $0 } }),
                    isEnabled: canEdit(), accessibilityName: AppLanguage.localized("Your corrected sentence"),
                    minLines: 2, maxLines: 5)
                    .overlay(alignment: .topLeading) {
                        if textAnswer.isEmpty {
                            Text(AppLanguage.localized("Your corrected sentence"))
                                .foregroundStyle(.tertiary).padding(8)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.border).allowsHitTesting(false))
                    .disabled(lastGrade != nil)
            }

        case .transform:
            VStack(alignment: .leading, spacing: 8) {
                NoSuggestionsTextField(placeholder: AppLanguage.localized("Your corrected sentence"), text: Binding(
                    get: { textAnswer }, set: { if canEdit() { textAnswer = $0 } }),
                    isEnabled: canEdit(), returnKeyType: .done, capitalization: .sentences, dismissOnReturn: true,
                    allowEmptyReturn: true)
                    .disabled(lastGrade != nil)
                apostropheChips { ch in
                    if canEdit() { textAnswer += ch }
                }
            }

        case .orderWords:
            VStack(alignment: .leading, spacing: 10) {
                let built = GrammarExerciseAnswerInput.orderWordsText(item: item, selectedIndices: orderedIndices) ?? ""
                Text(built.isEmpty ? AppLanguage.localized("Tap words below in order…") : built)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(built.isEmpty ? AppTheme.textSecondary : AppTheme.textPrimary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(12)
                    .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 12))

                WrappingHStack(spacing: 8) {
                    ForEach(Array(item.tokens.enumerated()), id: \.offset) { idx, token in
                        let used = orderedIndices.contains(idx)
                        Button(token) {
                            guard canEdit() else { return }
                            if let pos = orderedIndices.firstIndex(of: idx) {
                                orderedIndices.remove(at: pos)
                            } else {
                                orderedIndices.append(idx)
                            }
                            textAnswer = GrammarExerciseAnswerInput.orderWordsText(item: item, selectedIndices: orderedIndices) ?? ""
                        }
                        .buttonStyle(.adaptiveBordered)
                        .opacity(used ? 0.45 : 1.0)
                    }
                }
            }

        case .freeWrite:
            VStack(alignment: .leading, spacing: 8) {
                NoSuggestionsAssessmentEditor(text: Binding(get: { textAnswer }, set: { if canEdit() { editCoachText($0) } }),
                    isEnabled: canEdit(), accessibilityName: item.prompt)
                    .frame(minHeight: 110)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.border).allowsHitTesting(false))
                let wordCount: Int? = analysisFits(item) ? textAnswer.split(whereSeparator: { $0.isWhitespace }).count : nil
                let currentCoachLoading = coachLoading && coachAttempt.map { coachCurrent($0, session: session) } == true
                if let wordCount {
                    Text(String(format: AppLanguage.localized("%d / %d words · Self-check practice (never awards permanent mastery alone)"), wordCount, item.minWords))
                        .font(.caption2)
                        .foregroundStyle(AppTheme.textSecondary)
                }

                ForEach(Array(item.rubric.enumerated()), id: \.offset) { idx, criterion in
                    Toggle(criterion, isOn: Binding(
                        get: { rubricChecks[idx] == true },
                        set: { if canEdit() { rubricChecks[idx] = $0 } }
                    ))
                    .font(.caption)
                }

                HStack(spacing: 8) {
                    Button(showModelAnswer ? AppLanguage.localized("Hide Model Answer") : AppLanguage.localized("Show Model Answer")) {
                        guard questionCurrent(session, visit: renderedVisit, index: renderedIndex) else { return }
                        showModelAnswer.toggle()
                    }
                    .buttonStyle(.adaptiveBordered)

                    Button {
                        guard canEdit(), let round = session.round, analysisFits(item),
                              textAnswer.split(whereSeparator: { $0.isWhitespace }).count >= 3 else { return }
                        if coachLoading, let active = coachAttempt, coachCurrent(active, session: session) { return }
                        retireCoach()
                        let request = GrammarCoachRequest(id: UUID(), round: round,
                            visit: renderedVisit, index: renderedIndex, inputRevision: coachInputRevision,
                            text: textAnswer, language: settings.appLanguage.rawValue)
                        coachAttempt = request
                        coachLoading = true
                        coachTask = Task { @MainActor in
                            defer {
                                // A cancelled/stale attempt must never clear the
                                // loading state of a successor attempt.
                                if coachAttempt?.id == request.id && coachLoading { retireCoach() }
                            }
                            guard !Task.isCancelled, lastGrade == nil,
                                  coachCurrent(request, session: session) else { return }
                            let res = await SupabaseSyncClient.shared.offlineStudyFeedback(
                                action: "grammar_write_coach",
                                headword: session.title,
                                targetLang: "en",
                                baseLang: request.language,
                                pos: nil,
                                translations: [],
                                example: item.prompt,
                                learnerLevel: session.levelId,
                                learnerGoal: "grammar",
                                userInput: request.text,
                                grammarTopicId: activeTopicId,
                                grammarRule: activeKeyPointsMd,
                                rubric: item.rubric,
                                modelAnswer: item.modelAnswers.first
                            )
                            guard !Task.isCancelled, lastGrade == nil,
                                  coachCurrent(request, session: session) else { return }
                            coachResponse = res
                            coachLoading = false
                            coachTask = nil
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if currentCoachLoading {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "sparkles")
                            }
                            Text(currentCoachLoading ? AppLanguage.localized("Getting coach feedback…") : AppLanguage.localized("Check writing offline"))
                        }
                    }
                    .buttonStyle(.adaptiveBordered)
                    .disabled((wordCount.map { $0 < 3 } ?? true) || currentCoachLoading || !canEdit())
                }

                if showModelAnswer, let model = item.modelAnswers.first {
                    Text(model)
                        .font(.caption)
                        .padding(10)
                        .background(AppTheme.accentSoft.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                }

                if let request = coachAttempt, coachCurrent(request, session: session), let coachResponse {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(coachResponse.label)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(AppTheme.secondary)
                        Text(coachResponse.text)
                            .font(.caption)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(AppTheme.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    @ViewBuilder
    private func apostropheChips(onTap: @escaping (String) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(["'", "n't", "'m", "'re", "'s", "'ve", "?"], id: \.self) { token in
                    Button(token) { onTap(token) }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.adaptiveBordered)
                }
            }
        }
    }

    @ViewBuilder
    private func summaryView(session: LoadedGrammarSession) -> some View {
        let autoIndices = session.items.indices.filter { session.items[$0].type.isAutoGraded }
        let totalAuto = max(1, autoIndices.count)
        let correctAuto = autoIndices.filter { gradedItems[$0] == true }.count
        let pct = autoIndices.isEmpty ? 0 : (correctAuto * 100) / totalAuto
        let passed = !autoIndices.isEmpty && (Double(correctAuto) / Double(totalAuto)) >= session.passMark
        let uniqueMissed = Array(Set(missedByIndex.values)).sorted()
        let renderedVisit = visitID

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                AppCard(backgroundColor: (autoIndices.isEmpty ? AppTheme.accentSoft : (passed ? AppTheme.success : AppTheme.error)).opacity(0.10)) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(
                            session.testScope == "level" && passed
                                ? AppLanguage.localized("Course Level Completed!")
                                : (session.isTest
                                    ? (passed ? String(format: AppLanguage.localized("Test Passed (%d%%)"), pct) : String(format: AppLanguage.localized("Review & Try Again (%d%%)"), pct))
                                    : (autoIndices.isEmpty ? AppLanguage.localized("Done")
                                        : String(format: AppLanguage.localized("Practice Complete (%d%%)"), pct)))
                        )
                        .font(.title3.weight(.bold))
                        if !autoIndices.isEmpty {
                            Text(String(format: AppLanguage.localized("%d / %d auto-graded items correct · Pass threshold %d%%"), correctAuto, totalAuto, Int(session.passMark * 100)))
                                .font(.subheadline)
                        }
                        if session.testScope == "level" && passed {
                            Text(String(format: AppLanguage.localized("Internal course milestone completed for %@ (not an official CEFR certification)."), session.levelId))
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                    }
                    .padding(16)
                }

                if session.isTest && !passed {
                    let targets = uniqueMissed.isEmpty ? [session.targetId] : uniqueMissed
                    AppCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(AppLanguage.localized("Targeted Remediation")).font(.headline)
                            Text(AppLanguage.localized("Review Form and Common Mistakes for each missed topic, then retake."))
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                            if !session.remediationMd.isEmpty {
                                GrammarMarkdownSectionView(markdown: session.remediationMd)
                            }
                            ForEach(targets, id: \.self) { tId in
                                HStack(spacing: 8) {
                                    Button(String(format: AppLanguage.localized("%@ · Form"), tId)) {
                                        guard finished, finishEntitled(session, visit: renderedVisit), let token = session.round else { return }
                                        visitID = UUID()
                                        remediationTopic = GrammarTopicLaunch(topicId: tId, step: 2, round: token)
                                    }
                                    .buttonStyle(.adaptiveBordered)
                                    Button(String(format: AppLanguage.localized("%@ · Notes & P2"), tId)) {
                                        guard finished, finishEntitled(session, visit: renderedVisit), let token = session.round else { return }
                                        visitID = UUID()
                                        remediationTopic = GrammarTopicLaunch(topicId: tId, step: 3, round: token)
                                    }
                                    .buttonStyle(.adaptiveBordered)
                                }
                            }
                        }
                        .padding(14)
                    }
                }

                if let proof = confirmedPracticeCompletion, finished, completionAttempted, !completionError,
                   proof.round == session.round, proof.childVisit == renderedVisit,
                   proof.owner == mountedOwner, let onTakeMasteryTest,
                   finishEntitled(session, visit: renderedVisit), masteryAvailable?(proof) == true {
                    Button(AppLanguage.localized("Take Mastery Test")) {
                        guard finished, completionAttempted, !completionError,
                              confirmedPracticeCompletion == proof, proof.childVisit == visitID,
                              proof.owner == mountedOwner, finishEntitled(session, visit: renderedVisit),
                              masteryAvailable?(proof) == true, onTakeMasteryTest(proof) else { return }
                        closeVisit(renderedVisit, route: proof.round.route)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .frame(maxWidth: .infinity)
                }

                // Continue Anyway scheduling remains held until a durable failed
                // attempt and current fail streak can be admitted together.
                // Targeted remediation and ordinary Retake/Done stay available.

                HStack(spacing: 10) {
                    Button(AppLanguage.localized("Retake")) {
                        guard finished, completionAttempted, finishEntitled(session, visit: renderedVisit),
                              let token = session.round else { return }
                        beginNewRound(retiring: token, visit: renderedVisit)
                    }
                    .buttonStyle(.adaptiveBordered)
                    .frame(maxWidth: .infinity)

                    Button(AppLanguage.localized("Done")) {
                        guard let route = session.round?.route else { return }
                        closeVisit(renderedVisit, route: route)
                    }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(16)
        }
    }

    private func buildSubmittedAnswer(for item: GrammarItem) -> String {
        switch item.type {
        case .gapFill:
            return blankAnswers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: " | ")
        case .orderWords:
            return GrammarExerciseAnswerInput.orderWordsText(item: item, selectedIndices: orderedIndices) ?? ""
        case .match:
            return matchedPairs.keys.sorted().map { "\($0) -> \(matchedPairs[$0] ?? "")" }.joined(separator: "; ")
        default:
            return textAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func resetItemState(for item: GrammarItem) {
        // Editing the original sentence is the productive correction task;
        // the displayed stem is not an answer or auto-submitted.
        textAnswer = GrammarExerciseAnswerInput.initialText(for: item)
        blankAnswers = Array(repeating: "", count: item.blanks.count)
        activeBlankIndex = 0
        focusedBlankIndex = nil
        orderedIndices = []
        selectedLeft = nil
        matchedPairs = [:]
        rubricChecks = [:]
        showModelAnswer = false
        retireCoach()
        hintTier = 0
        lastGrade = nil
    }

    private func loadSession(round: GrammarExerciseRoundToken) {
        session = nil
        currentIndex = 0
        gradedItems = [:]
        missedByIndex = [:]
        appealedIndices = []
        confidenceByIndex = [:]
        submittedByIndex = [:]
        finished = false
        completionAttempted = false
        completionError = false
        confirmedPracticeCompletion = nil
        pendingMistakes = []

        func shuffledIfNeeded(_ items: [GrammarItem]) -> [GrammarItem] {
            shuffleSeed == 0 ? items : items.shuffled()
        }

        let loaded: LoadedGrammarSession? = {
            switch scopeType {
            case "practice":
                let parts = targetId.split(separator: "-")
                let topicId = parts.count >= 3 ? parts.prefix(3).joined(separator: "-") : targetId
                guard let topic = try? repository.loadTopic(id: topicId) else { return nil }
                guard let idx = topic.practice.firstIndex(where: { $0.id == targetId }),
                      (0...3).contains(idx) else { return nil }
                let ex = topic.practice[idx]
                return LoadedGrammarSession(
                    title: "\(topic.index.title) · \(ex.stage.uppercased())",
                    instruction: ex.instruction,
                    isTest: false,
                    testScope: "practice",
                    targetId: topic.index.id,
                    unitId: topic.index.unitId,
                    levelId: topic.index.level,
                    passMark: 0.75,
                    keyPointsMd: topic.sections["Key Points"] ?? "",
                    practiceStageIndex: idx,
                    items: shuffledIfNeeded(ex.items)
                )
            case "topic_test":
                guard let topic = try? repository.loadTopic(id: targetId), let test = topic.test else { return nil }
                return LoadedGrammarSession(
                    title: "\(topic.index.title) · Topic Test",
                    instruction: test.instruction,
                    isTest: true,
                    testScope: "topic",
                    targetId: topic.index.id,
                    unitId: topic.index.unitId,
                    levelId: topic.index.level,
                    passMark: test.passMark,
                    keyPointsMd: "",
                    remediationMd: topic.sections["Remediation and Review"] ?? "",
                    items: shuffledIfNeeded(test.items)
                )
            case "unit_review":
                guard let unit = try? repository.loadUnit(id: targetId), let rev = unit.review else { return nil }
                return LoadedGrammarSession(
                    title: "\(unit.index.id) · Unit Review",
                    instruction: rev.instruction,
                    isTest: false,
                    testScope: "unit_review",
                    targetId: unit.index.id,
                    unitId: unit.index.id,
                    levelId: unit.index.level,
                    passMark: 0.75,
                    keyPointsMd: "",
                    items: shuffledIfNeeded(rev.items)
                )
            case "unit_test":
                guard let unit = try? repository.loadUnit(id: targetId), let test = unit.unitTest else { return nil }
                return LoadedGrammarSession(
                    title: "\(unit.index.id) · Unit Test",
                    instruction: test.instruction,
                    isTest: true,
                    testScope: "unit",
                    targetId: unit.index.id,
                    unitId: unit.index.id,
                    levelId: unit.index.level,
                    passMark: test.passMark,
                    keyPointsMd: "",
                    items: shuffledIfNeeded(test.items)
                )
            case "level_test":
                guard let test = try? repository.loadLevelTest(level: targetId) else { return nil }
                return LoadedGrammarSession(
                    title: "\(targetId) Level Exit Test",
                    instruction: test.instruction,
                    isTest: true,
                    testScope: "level",
                    targetId: targetId,
                    unitId: targetId,
                    levelId: targetId,
                    passMark: test.passMark,
                    keyPointsMd: "",
                    items: shuffledIfNeeded(test.items)
                )
            case "fsrs_review":
                let seenIds = Set(settings.recentGrammarFsrsItemIds)
                func prioritizedItems(topic: GrammarTopicDetail) -> [GrammarItem] {
                    let all = (topic.practice.filter { $0.stage != "free" }.flatMap(\.items) + (topic.test?.items ?? []))
                        .filter { $0.type.isAutoGraded }
                    let unseen = all.filter { !seenIds.contains($0.id) }.shuffled()
                    let seen = all.filter { seenIds.contains($0.id) }.shuffled()
                    return unseen + seen
                }

                // Capture immutable due evidence from the actual mounted store,
                // not a potentially stale environment-context object.
                let reviewLoadContext = ModelContext(modelContext.container)
                reviewLoadContext.autosaveEnabled = false
                let reviewLoadedAt = Date.now
                @MainActor
                func dueSnapshot(for detail: GrammarTopicDetail) -> GrammarExerciseCompletionStorage.TopicSnapshot? {
                    guard let row = try? GrammarExerciseCompletionStorage.topic(in: reviewLoadContext,
                        id: detail.index.id, unit: detail.index.unitId, level: detail.index.level,
                        requireExisting: true),
                        let earned = try? GrammarRecordedEvidence.hasPass(.init(.topic, detail.index.id), in: reviewLoadContext),
                        GrammarRecordedEvidence.isDue(row, now: reviewLoadedAt, earnedPass: earned)
                    else { return nil }
                    return GrammarExerciseCompletionStorage.TopicSnapshot(row)
                }
                if targetId == "interleaved" {
                    let now = reviewLoadedAt
                    guard let course = try? repository.loadIndex(),
                          let targets = GrammarRecordedEvidence.courseTargets(course),
                          let currentRows = try? GrammarRecordedEvidence.readRows(in: reviewLoadContext, targets: targets)
                    else { return nil }
                    let dueList = currentRows
                        .filter { row in
                            guard let due = row.nextReviewAt, due.timeIntervalSinceReferenceDate.isFinite else { return false }
                            return due <= now
                        }
                        .sorted { lhs, rhs in
                            let a = lhs.nextReviewAt ?? .distantFuture, b = rhs.nextReviewAt ?? .distantFuture
                            if a != b { return a < b }
                            return lhs.topicId.utf8.lexicographicallyPrecedes(rhs.topicId.utf8)
                        }
                    var topicQueues: [(GrammarTopicDetail, [GrammarItem])] = []
                    var kpMap: [String: String] = [:]
                    var snapshots: [String: GrammarExerciseCompletionStorage.TopicSnapshot] = [:]
                    for rec in dueList {
                        if topicQueues.count == 3 { break }
                        if let detail = try? repository.loadTopic(id: rec.topicId),
                           detail.index.id.utf8.elementsEqual(rec.topicId.utf8), let snapshot = dueSnapshot(for: detail) {
                            let q = Array(prioritizedItems(topic: detail).prefix(3))
                            if !q.isEmpty {
                                topicQueues.append((detail, q))
                                snapshots[detail.index.id] = snapshot
                                kpMap[detail.index.id] = detail.sections["Key Points"] ?? ""
                            }
                        }
                    }
                    guard !topicQueues.isEmpty else { return nil }
                    var interleaved: [GrammarItem] = []
                    var itemTopicMap: [Int: String] = [:]
                    while interleaved.count < 8 && topicQueues.contains(where: { !$0.1.isEmpty }) {
                        for idx in topicQueues.indices {
                            if !topicQueues[idx].1.isEmpty && interleaved.count < 8 {
                                let nextItem = topicQueues[idx].1.removeFirst()
                                itemTopicMap[interleaved.count] = topicQueues[idx].0.index.id
                                interleaved.append(nextItem)
                            }
                        }
                    }
                    let firstMeta = topicQueues[0].0.index
                    return LoadedGrammarSession(
                        title: "",
                        instruction: "",
                        isTest: false,
                        testScope: "fsrs_review",
                        targetId: firstMeta.id,
                        unitId: firstMeta.unitId,
                        levelId: firstMeta.level,
                        passMark: 0.75,
                        keyPointsMd: kpMap[firstMeta.id] ?? "",
                        itemTopicIds: itemTopicMap,
                        itemKeyPointsByTopic: kpMap,
                        fsrsMode: "interleaved",
                        fsrsTopicSnapshots: snapshots,
                        items: interleaved
                    )
                } else {
                    guard let topic = try? repository.loadTopic(id: targetId),
                          topic.index.id.utf8.elementsEqual(targetId.utf8),
                          let snapshot = dueSnapshot(for: topic) else { return nil }
                    let pool = Array(prioritizedItems(topic: topic).prefix(6))
                    let kp = topic.sections["Key Points"] ?? ""
                    return LoadedGrammarSession(
                        title: topic.index.title,
                        instruction: "",
                        isTest: false,
                        testScope: "fsrs_review",
                        targetId: topic.index.id,
                        unitId: topic.index.unitId,
                        levelId: topic.index.level,
                        passMark: 0.75,
                        keyPointsMd: kp,
                        itemKeyPointsByTopic: [topic.index.id: kp],
                        fsrsMode: "single",
                        fsrsTopicSnapshots: [topic.index.id: snapshot],
                        items: pool
                    )
                }
            default:
                return nil
            }
        }()

        guard sessionOwnerCurrent(), loadAdmission.current == round,
              round.route == routeKey, round.seed == shuffleSeed, var bound = loaded else { return }
        bound.round = round
        session = bound
        if let first = bound.items.first { resetItemState(for: first) }
    }

    @MainActor
    private func persistCompletion(session: LoadedGrammarSession, visit: UUID, index: Int) -> Bool {
        typealias Storage = GrammarExerciseCompletionStorage
        guard completionAttempted, finishEntitled(session, visit: visit, index: index),
              let token = session.round, !session.items.isEmpty,
              index == session.items.count - 1 else { return false }
        let sessionId = token.id.uuidString
        guard submittedByIndex.values.allSatisfy(GrammarExerciseAnswerInput.fitsSubmitted),
              pendingMistakes.allSatisfy({ $0.sessionId == sessionId &&
                GrammarExerciseAnswerInput.fitsDiagnostic($0.actualText) }) else { return false }
        let autoIndices = session.items.indices.filter { session.items[$0].type.isAutoGraded }
        guard autoIndices.allSatisfy({ gradedItems[$0] != nil }),
              session.items.indices.filter({ !session.items[$0].type.isAutoGraded }).allSatisfy({
                  let item = session.items[$0]
                  guard item.type == .freeWrite else { return false }
                  return (submittedByIndex[$0] ?? "").split(whereSeparator: { $0.isWhitespace }).count >= max(1, item.minWords)
              }) else { return false }

        func evidence(_ indices: [Int], receptive: Bool) -> Double? {
            GrammarExerciseMastery.ratio(indices: indices.filter {
                session.items[$0].type.isReceptive == receptive
            }, grades: gradedItems)
        }

        let now = Date.now
        // Even an unconfirmed save may have committed. Retire cached read
        // evidence on any completion attempt that reaches the writer.
        defer { settings.invalidateGrammarEvidence() }
        do {
            try Storage.commit(in: modelContext.container, current: { finishEntitled(session, visit: visit, index: index) }) { writer in
                var checks: [Storage.Readback] = []
                let xp: Int
                switch session.testScope {
                case "practice":
                    guard (0...3).contains(session.practiceStageIndex) else { throw Storage.Failure.unavailable }
                    let record = try Storage.topic(in: writer, id: session.targetId,
                        unit: session.unitId, level: session.levelId, requireExisting: false)
                    record.lessonStageMask |= 1 << (4 + session.practiceStageIndex)
                    let isFreeWrite = autoIndices.isEmpty || session.practiceStageIndex == 3
                    if !isFreeWrite {
                        record.receptiveMastery = GrammarExerciseMastery.practice(record.receptiveMastery,
                            evidence(autoIndices, receptive: true))
                        record.productiveMastery = GrammarExerciseMastery.practice(record.productiveMastery,
                            evidence(autoIndices, receptive: false))
                    }
                    record.updatedAt = now
                    checks.append(Storage.verifyTopic(record))
                    xp = isFreeWrite ? 10 : 12
                case "unit_review":
                    guard !autoIndices.isEmpty else { throw Storage.Failure.unavailable }
                    xp = 15
                case "fsrs_review":
                    guard !autoIndices.isEmpty,
                          session.fsrsMode != "interleaved" || autoIndices.allSatisfy({ session.itemTopicIds[$0] != nil }) else {
                        throw Storage.Failure.unavailable
                    }
                    let grouped = Dictionary(grouping: autoIndices) { session.itemTopicIds[$0] ?? session.targetId }
                    for (tid, indices) in grouped {
                        guard let detail = try repository.loadTopic(id: tid),
                              detail.index.id == tid else { throw Storage.Failure.unavailable }
                        let record = try Storage.topic(in: writer, id: tid, unit: detail.index.unitId,
                            level: detail.index.level, requireExisting: true)
                        guard let captured = session.fsrsTopicSnapshots[tid],
                              Storage.currentDue(captured, record: record, now: now),
                              try GrammarRecordedEvidence.hasPass(.init(.topic, tid), in: writer),
                              GrammarRecordedEvidence.isDue(record, now: now, earnedPass: true)
                        else { throw Storage.Failure.unavailable }
                        let correctCount = indices.filter { gradedItems[$0] == true }.count
                        let ratio = Double(correctCount) / Double(indices.count)
                        let guessedCount = indices.filter { gradedItems[$0] == true && confidenceByIndex[$0] == "guessed" }.count
                        let anyGuessed = guessedCount > 0 && guessedCount >= correctCount
                        let rating: FsrsRating = ratio < 0.65 ? .again : ((ratio < 0.85 || anyGuessed) ? .hard : (ratio >= 0.95 ? .easy : .good))
                        let fsrsState = FsrsState(stabilityDays: record.stabilityDays, difficulty: record.difficulty,
                            reps: record.repetitions, lapses: record.lapses, vocabState: .review)
                        let elapsed = record.lastReviewedAt.map { max(0.0, now.timeIntervalSince($0) / 86_400.0) } ?? 0.0
                        let scheduled = FsrsScheduler.review(current: fsrsState, rating: rating, elapsedDays: elapsed,
                            context: ReviewContext(skill: .production))
                        record.receptiveMastery = GrammarExerciseMastery.review(record.receptiveMastery,
                            evidence(indices, receptive: true))
                        record.productiveMastery = GrammarExerciseMastery.review(record.productiveMastery,
                            evidence(indices, receptive: false))
                        record.stabilityDays = scheduled.state.stabilityDays
                        record.difficulty = scheduled.state.difficulty
                        record.repetitions = scheduled.state.reps
                        record.lapses = scheduled.state.lapses
                        record.lastReviewedAt = now
                        record.nextReviewAt = scheduled.nextReviewAt
                        record.updatedAt = now
                        checks.append(Storage.verifyTopic(record))
                    }
                    xp = 15
                case "topic", "unit", "level":
                    guard session.isTest, !autoIndices.isEmpty else { throw Storage.Failure.unavailable }
                    let correctCount = autoIndices.filter { gradedItems[$0] == true }.count
                    let total = autoIndices.count
                    let pct = (correctCount * 100) / total
                    let passed = (Double(correctCount) / Double(total)) >= session.passMark
                    // A genuine prior pass must precede this new attempt.
                    // A raw legacy passed flag is not prior evidence.
                    let priorEvidence: GrammarRecordedEvidence.Summary?
                    if session.testScope == "topic" {
                        priorEvidence = try GrammarRecordedEvidence.readForTopicRetest(.init(.topic, session.targetId), in: writer)
                    } else {
                        priorEvidence = nil
                    }
                    let priorEarned = priorEvidence?.passed == true
                    let priorAttempt = priorEvidence?.hasRecordedAttempt == true
                    let missedData = try JSONEncoder().encode(Array(Set(missedByIndex.values)).sorted())
                    guard let missedJson = String(data: missedData, encoding: .utf8) else { throw Storage.Failure.unavailable }
                    let attempt = GrammarTestAttemptRecord(id: sessionId, scope: session.testScope, targetId: session.targetId,
                        scorePct: pct, correctCount: correctCount, totalCount: total, passed: passed,
                        missedTargetsJson: missedJson)
                    let attemptId = attempt.id
                    let createdAt = attempt.createdAt
                    var attemptQuery = FetchDescriptor<GrammarTestAttemptRecord>(predicate: #Predicate { $0.id == attemptId })
                    attemptQuery.fetchLimit = 2
                    guard try writer.fetch(attemptQuery).isEmpty else { throw Storage.Failure.ambiguous }
                    writer.insert(attempt)
                    checks.append { reader in
                        let rows = try reader.fetch(attemptQuery)
                        guard rows.count == 1, let row = rows.first else { return false }
                        return row.scope == session.testScope && row.targetId == session.targetId &&
                            row.scorePct == pct && row.correctCount == correctCount && row.totalCount == total &&
                            row.passed == passed && row.missedTargetsJson == missedJson && row.createdAt == createdAt
                    }
                    if session.testScope == "topic" {
                        let record = try Storage.topic(in: writer, id: session.targetId,
                            unit: session.unitId, level: session.levelId, requireExisting: false)
                        // A diagnostic-only historical scheduler state is not
                        // inherited by the first genuinely recorded test.
                        let fsrsState = priorAttempt && (record.stabilityDays > 0 || record.repetitions > 0)
                            ? FsrsState(stabilityDays: record.stabilityDays, difficulty: record.difficulty,
                                reps: record.repetitions, lapses: record.lapses, vocabState: priorEarned ? .review : .learning)
                            : FsrsState()
                        let rating: FsrsRating = !passed ? .again : (pct >= 95 ? .easy : .good)
                        let elapsed = priorAttempt ? (record.lastReviewedAt.map { max(0.0, now.timeIntervalSince($0) / 86_400.0) } ?? 0.0) : 0.0
                        let scheduled = FsrsScheduler.review(current: fsrsState, rating: rating, elapsedDays: elapsed, skill: .production)
                        record.bestScorePct = max(record.bestScorePct, pct)
                        record.passed = record.passed || passed
                        record.receptiveMastery = GrammarExerciseMastery.test(record.receptiveMastery,
                            evidence(autoIndices, receptive: true))
                        record.productiveMastery = GrammarExerciseMastery.test(record.productiveMastery,
                            evidence(autoIndices, receptive: false))
                        record.stabilityDays = scheduled.state.stabilityDays
                        record.difficulty = scheduled.state.difficulty
                        record.repetitions = scheduled.state.reps
                        record.lapses = scheduled.state.lapses
                        record.lastReviewedAt = now
                        if GrammarRecordedEvidence.shouldScheduleAfterTest(priorEarned: priorEarned, passed: passed) {
                            record.nextReviewAt = max(now.addingTimeInterval(86_400), scheduled.nextReviewAt)
                        } // Preserve an unproven historical date without making it actionable.
                        record.weakTargetsJson = missedJson
                        record.updatedAt = now
                        checks.append(Storage.verifyTopic(record))
                    }
                    xp = passed ? (session.testScope == "level" ? 60 : (session.testScope == "unit" ? 35 : 20)) : 8
                default:
                    throw Storage.Failure.unavailable
                }
                for draft in pendingMistakes {
                    let row = ErrorEventRecord(id: draft.id, category: draft.category, source: draft.source, itemId: draft.itemId,
                        sessionId: draft.sessionId, expectedText: draft.expectedText, actualText: draft.actualText)
                    let id = row.id
                    var d = FetchDescriptor<ErrorEventRecord>(predicate: #Predicate { $0.id == id })
                    d.fetchLimit = 2
                    guard try writer.fetch(d).isEmpty else { throw Storage.Failure.ambiguous }
                    writer.insert(row)
                    checks.append { reader in
                        let rows = try reader.fetch(d)
                        guard rows.count == 1, let stored = rows.first else { return false }
                        return stored.id == draft.id && stored.category == draft.category && stored.source == draft.source &&
                            stored.itemId == draft.itemId && stored.sessionId == draft.sessionId &&
                            stored.expectedText == draft.expectedText && stored.actualText == draft.actualText
                    }
                }
                checks.append(try Storage.addDailyXP(xp, now: now, context: writer))
                return checks
            }
            guard finishEntitled(session, visit: visit, index: index) else { return false }
            if session.testScope == "fsrs_review" {
                settings.recordGrammarFsrsSeenItems(session.items.map(\.id))
            }
            return finishEntitled(session, visit: visit, index: index)
        } catch {
            // A save or readback failure may be ambiguous. Do not advertise progress,
            // retry blindly, or move to the reward/next-stage screen.
            return false
        }
    }
}

private struct GrammarTopicLaunch: Identifiable {
    let topicId: String
    let step: Int
    let round: GrammarExerciseRoundToken
    var id: String { "\(round.id.uuidString):\(topicId):\(step)" }
}

private struct WrappingHStack: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widthUsed: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            x += size.width + spacing
            widthUsed = max(widthUsed, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : widthUsed, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + spacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
