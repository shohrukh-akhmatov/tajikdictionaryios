import Foundation
import SwiftData
import SwiftUI
import UIKit

/** Exact local round and question admission; does not establish learner/store ownership. */
struct FluencySprintAcceptedAttempts {
    enum End: Equatable {
        case noAnswers
        case answered
    }

    private(set) var roundID: UUID?
    private(set) var result: End?
    private(set) var count = 0

    mutating func begin() -> UUID {
        let next = UUID()
        roundID = next
        result = nil
        count = 0
        return next
    }

    func isActive(_ round: UUID) -> Bool {
        roundID == round && result == nil
    }

    mutating func retire() {
        roundID = nil
        result = nil
    }

    mutating func accept(
        round: UUID, renderedQuestion: Int, currentQuestion: Int,
        remaining: Int, feedbackPending: Bool, validChoice: Bool
    ) -> Bool {
        guard isActive(round), renderedQuestion == currentQuestion, currentQuestion == count,
              remaining > 0, !feedbackPending, validChoice else { return false }
        count += 1
        return true
    }

    mutating func finish(round: UUID, remaining: Int, allAnswered: Bool = false) -> End? {
        guard isActive(round), remaining == 0 || (remaining > 0 && count > 0 && allAnswered) else { return nil }
        let end: End = count == 0 ? .noAnswers : .answered
        result = end
        return end
    }
}

/** Pure owner-scoped durable checkpoint for Fluency Sprint resume gating.
 *  Byte-exact UTF-8 matching ensures A->B->A profile replacement or canonically
 *  equivalent raw IDs can never resume another learner's or store incarnation's sprint. */
struct FluencySprintCheckpoint: Equatable, Codable, Sendable {
    let ownerID: String
    let storeIncarnation: String
    let stageIndex: Int
    let completedIDs: [Int64]
    let updatedAt: Date
    let isConfirmed: Bool

    init(
        ownerID: String,
        storeIncarnation: String,
        stageIndex: Int,
        completedIDs: [Int64],
        updatedAt: Date,
        isConfirmed: Bool = true
    ) {
        self.ownerID = ownerID
        self.storeIncarnation = storeIncarnation
        self.stageIndex = stageIndex
        self.completedIDs = completedIDs
        self.updatedAt = updatedAt
        self.isConfirmed = isConfirmed
    }

    var isStructurallyValid: Bool {
        guard isConfirmed,
              Self.isValidToken(ownerID),
              Self.isValidToken(storeIncarnation),
              stageIndex >= 0,
              updatedAt.timeIntervalSince1970.isFinite,
              updatedAt.timeIntervalSince1970 > 0,
              completedIDs.allSatisfy({ $0 > 0 }),
              Set(completedIDs).count == completedIDs.count else {
            return false
        }
        return true
    }

    func matchesOwner(ownerID: String, storeIncarnation: String) -> Bool {
        guard isStructurallyValid,
              Self.isValidToken(ownerID),
              Self.isValidToken(storeIncarnation) else {
            return false
        }
        return self.ownerID.utf8.elementsEqual(ownerID.utf8)
            && self.storeIncarnation.utf8.elementsEqual(storeIncarnation.utf8)
    }

    func encodedConfirmed() -> Data? {
        guard isStructurallyValid else { return nil }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return try? encoder.encode(self)
    }

    static func decodeConfirmed(
        from data: Data?,
        expectedOwnerID: String,
        expectedStoreIncarnation: String
    ) -> FluencySprintCheckpoint? {
        guard let data, !data.isEmpty, data.count <= 65_536 else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let decoded = try? decoder.decode(FluencySprintCheckpoint.self, from: data),
              decoded.matchesOwner(ownerID: expectedOwnerID, storeIncarnation: expectedStoreIncarnation) else {
            return nil
        }
        return decoded
    }

    private static func isValidToken(_ value: String) -> Bool {
        guard !value.utf8.isEmpty, value.utf8.count <= 256, !value.utf8.contains(0) else {
            return false
        }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum FluencySprintLaunchAction: Equatable, Sendable {
    case start
    case resume(FluencySprintCheckpoint)

    var buttonTitleKey: String {
        switch self {
        case .start: return "Start"
        case .resume: return "Continue"
        }
    }

    static func resolve(
        checkpointData: Data?,
        expectedOwnerID: String,
        expectedStoreIncarnation: String
    ) -> FluencySprintLaunchAction {
        if let valid = FluencySprintCheckpoint.decodeConfirmed(
            from: checkpointData,
            expectedOwnerID: expectedOwnerID,
            expectedStoreIncarnation: expectedStoreIncarnation
        ) {
            return .resume(valid)
        }
        return .start
    }
}

/// Current stored practice evidence; numeric IDs alone never admit a word.
struct FluencyKnownRow: Equatable {
    let rowID: PersistentIdentifier
    let id: Int64
    let lang: String
    let headword: String
    let preview: String
    let known: Bool
    let suspended: Bool
    let state: String
    let reps: Int
    let stability: Double
    let reviewedAt: Date?

    init(_ row: FlashcardProgress) {
        rowID = row.persistentModelID
        id = row.entryId
        lang = row.lang
        headword = row.headword
        preview = row.preview
        known = row.isKnownSkipped
        suspended = row.isSuspended
        state = row.vocabState
        reps = row.repetitions
        stability = row.stabilityDays
        reviewedAt = row.lastReviewedAt
    }

    static func == (a: Self, b: Self) -> Bool {
        a.rowID == b.rowID && a.id == b.id &&
            a.lang.utf8.elementsEqual(b.lang.utf8) && a.headword.utf8.elementsEqual(b.headword.utf8) &&
            a.preview.utf8.elementsEqual(b.preview.utf8) && a.known == b.known &&
            a.suspended == b.suspended && a.state == b.state && a.reps == b.reps &&
            a.stability == b.stability && a.reviewedAt == b.reviewedAt
    }

    func eligible(mode: DictionaryMode, now: Date) -> Bool {
        guard FavoriteEntryFingerprint.isValidID(id), lang == mode.base.rawValue,
              QualifiedFavoriteSnapshotFields.validRequiredText(headword),
              QualifiedFavoriteSnapshotFields.validRequiredText(preview), !suspended,
              state != VocabState.suspended.rawValue, VocabState(rawValue: state) != nil,
              reps >= 0, stability.isFinite, stability >= 0 else { return false }
        if known { return true } // Explicit learner self-known, not proved mastery.
        guard let reviewedAt, reviewedAt.timeIntervalSince1970.isFinite,
              reviewedAt.timeIntervalSince1970 > 0, reviewedAt <= now, reps > 0 else { return false }
        return state == VocabState.known.rawValue || stability >= 7
    }
}

struct FluencyLocalSprintItem: Identifiable, Equatable {
    let source: FluencyKnownRow
    let optionRows: [FluencyKnownRow]
    var id: Int64 { source.id }
    var prompt: String { source.headword }
    var correctAnswer: String { source.preview }
    var options: [String] { optionRows.map(\.preview) }
}

enum FluencyLocalDeck {
    static let minimumRows = 8
    static let maxRows = 25

    static func eligible(_ rows: [FluencyKnownRow], mode: DictionaryMode, now: Date) -> [FluencyKnownRow] {
        let grouped = Dictionary(grouping: rows, by: \.id)
        return rows.filter { grouped[$0.id]?.count == 1 && $0.eligible(mode: mode, now: now) }
    }

    private static func meaningKey(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Called only with exact current qualified known rows. Every answer
    /// option is a distinct meaning from that local pool, never an unknown
    /// dictionary filler. A short/ambiguous pool stays unavailable.
    static func build(_ rows: [FluencyKnownRow]) -> [FluencyLocalSprintItem] {
        guard rows.count >= minimumRows, Set(rows.map(\.id)).count == rows.count else { return [] }
        guard Set(rows.map { meaningKey($0.preview) }).count >= 4 else { return [] }
        return rows.shuffled().prefix(maxRows).compactMap { entry in
            var seen = Set([meaningKey(entry.preview)])
            var options = [entry]
            for other in rows.shuffled() where other.id != entry.id {
                if seen.insert(meaningKey(other.preview)).inserted { options.append(other) }
                if options.count == 4 { break }
            }
            guard options.count == 4 else { return nil }
            return FluencyLocalSprintItem(source: entry, optionRows: options.shuffled())
        }
    }
}

struct FluencySprintLoadIdentity: Equatable {
    let visit: UUID
    let origin: WordGameLaunchOrigin
    let repositoryID: ObjectIdentifier?
}

struct FluencySprintLoadScope: Equatable {
    let generation: UUID
    let identity: FluencySprintLoadIdentity
}

/// Retain the one physical read slot until the actual asynchronous return.
struct FluencySprintLoadAdmission {
    struct Attempt: Equatable {
        let id: UUID
        let scope: FluencySprintLoadScope
    }
    enum Finish: Equatable { case ignored, current, retired }
    private(set) var active: Attempt?

    mutating func begin(scope: FluencySprintLoadScope?) -> Attempt? {
        guard active == nil, let scope, scope.identity.repositoryID != nil else { return nil }
        let attempt = Attempt(id: UUID(), scope: scope)
        active = attempt
        return attempt
    }

    func admits(_ attempt: Attempt, current: FluencySprintLoadScope?) -> Bool {
        active == attempt && attempt.scope == current
    }

    mutating func finish(_ attempt: Attempt, current: FluencySprintLoadScope?) -> Finish {
        guard active == attempt else { return .ignored }
        active = nil
        return attempt.scope == current ? .current : .retired
    }

    static func samePhysicalOwner(_ lhs: WordGameMountedOwner, _ rhs: WordGameMountedOwner) -> Bool {
        lhs == rhs && lhs.profileID.utf8.elementsEqual(rhs.profileID.utf8)
    }

    static func foregroundVisit(_ existing: UUID?, visible: Bool, active: Bool,
                                originalOwnerCurrent: Bool, retired: Bool) -> UUID? {
        guard visible, active, originalOwnerCurrent, !retired else { return nil }
        return existing ?? UUID()
    }
}

@MainActor
struct FluencySprintView: View {
    var initialCheckpointData: Data? = nil
    var expectedStoreIncarnation: String? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings

    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Environment(\.scenePhase) private var scenePhase

    @State private var items: [FluencyLocalSprintItem] = []
    @State private var qualifiedRows: [FluencyKnownRow] = []
    @State private var currentIndex = 0
    @State private var timeRemaining = 45
    @State private var correctCount = 0
    @State private var acceptedAttempts = FluencySprintAcceptedAttempts()
    private var attemptCount: Int { acceptedAttempts.count }
    @State private var isRunning = false
    @State private var isFinished = false
    @State private var isLoading = true
    @State private var awaitingLaunch = false
    @State private var lastChoiceFeedback: (choice: String, isCorrect: Bool)?
    @State private var timerTask: Task<Void, Never>?
    @State private var deadline: ContinuousClock.Instant?
    @State private var initialOwner: WordGameMountedOwner?
    @State private var initialRepository: ObjectIdentifier?
    @State private var routeRetired = false
    @State private var capturedInitialOwner = false
    @State private var requestedLoadIdentity: FluencySprintLoadIdentity?
    @State private var loadAdmission = FluencySprintLoadAdmission()
    @State private var visible = false
    @State private var visit: UUID?
    @State private var generation = UUID()
    @State private var loadedOrigin: WordGameLaunchOrigin?
    @State private var loadedRepository: ObjectIdentifier?
    @State private var unavailable = false

    // The legacy checkpoint parameters remain only for binary/source callers.
    // They cannot prove a stable ordered deck, cursor, meaning, deadline or
    // current physical store. Actual resume and durable result remain held.

    private var currentItem: FluencyLocalSprintItem? {
        guard items.indices.contains(currentIndex) else { return nil }
        return items[currentIndex]
    }

    var body: some View {
        let renderedRound = acceptedAttempts.roundID
        let renderedQuestion = currentIndex
        let renderedGeneration = generation
        let renderedVisit = visit
        let observedOrigin = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: mountedOrigin)
        let observedRepository = repository.map { ObjectIdentifier($0) }
        return NavigationStack {
            VStack(spacing: 18) {
                if isLoading && currentLoadScope() != nil {
                    ProgressView("Preparing 45s Fluency Sprint…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if unavailable || !loadedCurrent() {
                    ContentUnavailableView {
                        Label(AppLanguage.localized("Could not load this practice round"), systemImage: "exclamationmark.circle")
                    } actions: {
                        if retryAvailable {
                            Button(AppLanguage.localized("Retry practice round")) {
                                guard generation == renderedGeneration, visit == renderedVisit, retryAvailable,
                                      originalPhysicalOrigin() == observedOrigin,
                                      repository.map({ ObjectIdentifier($0) }) == observedRepository,
                                      unavailable || !loadedCurrent(), !(isLoading && currentLoadScope() != nil) else { return }
                                requestCurrentLoad(force: true)
                            }
                            .buttonStyle(.adaptiveBordered)
                        }
                    }
                } else if isFinished, let renderedRound, let result = acceptedAttempts.result {
                    sprintSummaryView(round: renderedRound, result: result)
                } else if awaitingLaunch, !items.isEmpty {
                    sprintLaunchGateView(generation: renderedGeneration, visit: renderedVisit)
                } else if let renderedRound, let item = currentItem {
                    HStack {
                        Label("\(timeRemaining)s", systemImage: "timer")
                            .font(.title2.monospacedDigit().bold())
                            .foregroundStyle(timeRemaining <= 10 ? .red : AppTheme.accent)
                        Spacer()
                        Text("\(correctCount) solved")
                            .font(.headline)
                            .foregroundStyle(.green)
                    }
                    .padding(.horizontal, 4)

                    ProgressView(value: Double(timeRemaining), total: 45.0)
                        .tint(timeRemaining <= 10 ? .red : AppTheme.accent)

                    Spacer()

                    AppCard(cornerRadius: 20) {
                        VStack(spacing: 10) {
                            Text("Quick Fluency Recall")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.textSecondary)
                            Text(item.prompt)
                                .font(.title.bold())
                                .multilineTextAlignment(.center)
                                .foregroundStyle(AppTheme.textPrimary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(24)
                    }

                    VStack(spacing: 10) {
                        ForEach(item.options, id: \.self) { option in
                            let bg: Color = {
                                guard let fb = lastChoiceFeedback, fb.choice == option else {
                                    return AppTheme.card
                                }
                                return fb.isCorrect ? Color.green.opacity(0.2) : Color.red.opacity(0.2)
                                }()
                            Button {
                                submitChoice(option, item: item, round: renderedRound, question: renderedQuestion,
                                             generation: renderedGeneration, visit: renderedVisit)
                            } label: {
                                Text(option)
                                    .font(.body.weight(.semibold))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding()
                                    .background(bg, in: RoundedRectangle(cornerRadius: 12))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12)
                                            .stroke(AppTheme.border, lineWidth: 1)
                                    )
                            }
                            .buttonStyle(.adaptivePlain)
                            .disabled(lastChoiceFeedback != nil)
                        }
                    }

                    Spacer()
                } else {
                    ContentUnavailableView(
                        "Not enough words yet",
                        systemImage: "hare.fill"
                    )
                }
            }
            .padding()
            .background(AppTheme.background)
            .navigationTitle("45s Fluency Sprint")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        retireVisit()
                        dismiss()
                    }
                }
            }
            .onAppear {
                visible = true
                if !capturedInitialOwner {
                    capturedInitialOwner = true
                    initialOwner = WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: mountedOrigin)
                    initialRepository = initialOwner == nil ? nil : repository.map { ObjectIdentifier($0) }
                }
                resumeForeground()
            }
            .onChange(of: observedOrigin) { _, observed in
                if let initialOwner, let observed,
                   !FluencySprintLoadAdmission.samePhysicalOwner(observed.owner, initialOwner) {
                    retireRoute()
                } else {
                    resumeForeground()
                }
            }
            .onChange(of: observedRepository) { _, observed in
                if let initialRepository, let observed, initialRepository != observed {
                    retireRoute()
                } else {
                    resumeForeground()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                retireVisit()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                resumeForeground()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { resumeForeground() }
                else { retireVisit() }
            }
            .onDisappear {
                visible = false
                retireVisit()
            }
        }
    }

    private func sprintSummaryView(round: UUID, result: FluencySprintAcceptedAttempts.End) -> some View {
        let accuracy = attemptCount > 0 ? Int((Double(correctCount) / Double(attemptCount) * 100.0).rounded()) : 0
        return VStack(spacing: 20) {
            Spacer()
            if result == .noAnswers {
                Image(systemName: "timer")
                    .font(.system(size: 56))
                    .foregroundStyle(AppTheme.textSecondary)
                    .accessibilityHidden(true)
                Text(AppLanguage.localized("fluency_sprint_no_answers"))
                    .font(.title.bold())
            } else {
                Image(systemName: "hare.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.green)

                Text("Sprint Complete!")
                    .font(.title.bold())

                AppCard {
                    HStack(spacing: 16) {
                        statColumn(title: AppLanguage.localized("Correct"), value: "\(correctCount)")
                        Divider().frame(height: 40)
                        statColumn(title: AppLanguage.localized("Accuracy"), value: "\(accuracy)%")
                    }
                    .padding()
                }
            }

            Button {
                restartSprint(round: round)
            } label: {
                Text("Run Another 45s Sprint")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.adaptiveBorderedProminent)
            .controlSize(.large)

            Button("Done") {
                guard loadedCurrent(), acceptedAttempts.roundID == round, acceptedAttempts.result != nil else { return }
                retireVisit()
                dismiss()
            }
            .buttonStyle(.adaptiveBordered)
            Spacer()
        }
    }

    private func statColumn(title: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.title2.bold())
            Text(title).font(.caption).foregroundStyle(AppTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var foreground: Bool {
        visible && scenePhase == .active && UIApplication.shared.applicationState == .active
    }

    private func originalPhysicalOrigin() -> WordGameLaunchOrigin? {
        guard !routeRetired, let initialOwner,
              let current = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: mountedOrigin),
              FluencySprintLoadAdmission.samePhysicalOwner(current.owner, initialOwner),
              settings.admitsMountedProfileAuthority(initialOwner) else { return nil }
        return current
    }

    private func currentMountedOrigin() -> WordGameLaunchOrigin? {
        guard foreground, visit != nil, !modelContext.hasChanges else { return nil }
        return originalPhysicalOrigin()
    }

    private var retryAvailable: Bool {
        guard foreground, visit != nil, originalPhysicalOrigin() != nil else { return false }
        if let initialRepository, let repository { return initialRepository == ObjectIdentifier(repository) }
        return true // missing repository/dirty context can repair without rebinding
    }

    private func currentLoadScope() -> FluencySprintLoadScope? {
        guard let visit, let origin = currentMountedOrigin(), let repository,
              let initialRepository, ObjectIdentifier(repository) == initialRepository,
              let identity = requestedLoadIdentity,
              identity == .init(visit: visit, origin: origin, repositoryID: initialRepository) else { return nil }
        return .init(generation: generation, identity: identity)
    }

    private func loadedCurrent() -> Bool {
        guard let origin = loadedOrigin, let repository, let loadedRepository,
              initialRepository == loadedRepository else { return false }
        return currentMountedOrigin() == origin && ObjectIdentifier(repository) == loadedRepository
    }

    private func captureStoredRows() throws -> [FluencyKnownRow] {
        let context = ModelContext(modelContext.container)
        context.autosaveEnabled = false
        var query = FetchDescriptor<FlashcardProgress>()
        query.fetchLimit = 65_537
        let rows = try context.fetch(query)
        guard rows.count <= 65_536 else { throw WordGameOwnedWriteError.notAttempted }
        return rows.map(FluencyKnownRow.init)
    }

    /// Re-admit exact immutable stored evidence, never remap or repair an ID.
    private func rowsCurrent(_ rows: [FluencyKnownRow], mode: DictionaryMode) -> Bool {
        guard currentMountedOrigin()?.mode == mode else { return false }
        let context = ModelContext(modelContext.container)
        context.autosaveEnabled = false
        let now = Date.now
        for row in rows {
            let id = row.id
            var query = FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == id })
            query.fetchLimit = 2
            guard let current = try? context.fetch(query), current.count == 1,
                  FluencyKnownRow(current[0]) == row, row.eligible(mode: mode, now: now) else { return false }
        }
        return !context.hasChanges && currentMountedOrigin()?.mode == mode
    }

    private func loadSprintItems(_ attempt: FluencySprintLoadAdmission.Attempt,
                                 repository: DictionaryRepository) async {
        let origin = attempt.scope.identity.origin
        let repoID = ObjectIdentifier(repository)
        let mode = origin.mode
        func admitsLoad() -> Bool {
            !Task.isCancelled && loadAdmission.admits(attempt, current: currentLoadScope()) &&
                attempt.scope.identity.repositoryID == repoID
        }
        guard admitsLoad() else { return }
        guard let rows = try? captureStoredRows(), admitsLoad() else {
            if admitsLoad() { unavailable = true }
            return
        }
        let eligible = FluencyLocalDeck.eligible(rows, mode: mode, now: .now)
        // No unknown-word filler for short pools, and no broad data audit.
        guard eligible.count >= FluencyLocalDeck.minimumRows else {
            loadedOrigin = origin
            loadedRepository = repoID
            return
        }
        var qualified: [FluencyKnownRow] = []
        for row in eligible.shuffled().prefix(64) {
            guard admitsLoad(), let language = Language(rawValue: row.lang) else { return }
            let proof = try? await repository.qualifiedFavoriteSnapshot(entryID: row.id, mode: mode,
                previewTarget: mode.translationTarget(for: language), displayedLang: row.lang,
                displayedHeadword: row.headword, displayedPreview: row.preview)
            guard admitsLoad() else { return }
            guard let proof, proof.mode == mode, proof.identity.entryID == row.id,
                  proof.lang.utf8.elementsEqual(row.lang.utf8),
                  proof.headword.utf8.elementsEqual(row.headword.utf8),
                  proof.preview.utf8.elementsEqual(row.preview.utf8) else { continue }
            qualified.append(row)
            if qualified.count == FluencyLocalDeck.maxRows { break }
        }
        guard admitsLoad() else { return }
        loadedOrigin = origin
        loadedRepository = repoID
        if qualified.count < FluencyLocalDeck.minimumRows { return }
        guard rowsCurrent(qualified, mode: mode), admitsLoad() else { unavailable = true; return }
        qualifiedRows = qualified
        items = FluencyLocalDeck.build(qualified)
        awaitingLaunch = !items.isEmpty
    }

    private func sprintLaunchGateView(generation expected: UUID, visit expectedVisit: UUID?) -> some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "hare.fill")
                .font(.system(size: 52))
                .foregroundStyle(AppTheme.accent)
            Text("45s Fluency Sprint")
                .font(.title2.bold())
            // A fresh local round only. Legacy checkpoints are intentionally
            // ignored, not rewritten, cleared or represented as Continue.
            Button(AppLanguage.localized("Start")) {
                guard generation == expected, visit == expectedVisit, awaitingLaunch, loadedCurrent() else { return }
                beginLocalRound()
            }
            .buttonStyle(.adaptiveBorderedProminent)
            .controlSize(.large)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func beginLocalRound() {
        guard loadedCurrent(), let mode = loadedOrigin?.mode, !items.isEmpty,
              rowsCurrent(qualifiedRows, mode: mode) else {
            unavailable = true
            awaitingLaunch = false
            return
        }
        awaitingLaunch = false
        correctCount = 0
        currentIndex = 0
        lastChoiceFeedback = nil
        startTimer()
    }

    private func retireRound() {
        acceptedAttempts.retire()
        isRunning = false
        isFinished = false
        deadline = nil
        timerTask?.cancel()
        timerTask = nil
        lastChoiceFeedback = nil
    }

    private func resumeForeground() {
        guard foreground else { return }
        let next = FluencySprintLoadAdmission.foregroundVisit(visit, visible: visible, active: foreground,
            originalOwnerCurrent: originalPhysicalOrigin() != nil, retired: routeRetired)
        guard let next else { retireVisit(); unavailable = true; isLoading = false; return }
        if visit != next {
            requestedLoadIdentity = nil
            visit = next
        }
        requestCurrentLoad()
    }

    private func retireRoute() {
        routeRetired = true
        retireVisit()
        unavailable = true
        isLoading = false
    }

    private func retireVisit() {
        // Repeated scene/UIKit signals for the same interruption are idempotent.
        guard visit != nil || requestedLoadIdentity != nil || isRunning || isLoading else { return }
        visit = nil
        requestedLoadIdentity = nil
        beginReload()
        unavailable = true
    }

    private func requestCurrentLoad(force: Bool = false) {
        guard foreground, let visit, let origin = originalPhysicalOrigin() else {
            isLoading = false
            unavailable = true
            return
        }
        let repoID = repository.map { ObjectIdentifier($0) }
        if let repoID {
            if let initialRepository, initialRepository != repoID { retireRoute(); return }
            if initialRepository == nil { initialRepository = repoID }
        }
        let identity = FluencySprintLoadIdentity(visit: visit, origin: origin, repositoryID: repoID)
        // Same input events do not implicitly retry failed/short/ready rounds.
        guard force || requestedLoadIdentity != identity else { return }
        requestedLoadIdentity = identity
        beginReload()
        guard currentLoadScope() != nil else { unavailable = true; return }
        isLoading = true
        startPendingLoad()
    }

    private func startPendingLoad() {
        guard isLoading else { return }
        guard let scope = currentLoadScope(), let repository else {
            isLoading = false
            unavailable = true
            return
        }
        guard let attempt = loadAdmission.begin(scope: scope) else { return }
        Task { @MainActor in
            await loadSprintItems(attempt, repository: repository)
            switch loadAdmission.finish(attempt, current: currentLoadScope()) {
            case .current:
                isLoading = false
                if !loadedCurrent() { unavailable = true }
            case .retired:
                // Slot returned; only a still-current pending input can begin.
                startPendingLoad()
            case .ignored:
                break
            }
        }
    }

    private func beginReload() {
        retireRound()
        generation = UUID()
        loadedOrigin = nil
        loadedRepository = nil
        items = []
        qualifiedRows = []
        currentIndex = 0
        correctCount = 0
        timeRemaining = 45
        awaitingLaunch = false
        isLoading = false
        unavailable = false
    }

    private func currentRound(_ round: UUID, generation expected: UUID, visit expectedVisit: UUID?) -> Bool {
        !unavailable && !isLoading && loadedCurrent() &&
            generation == expected && visit == expectedVisit && acceptedAttempts.isActive(round)
    }

    /// The local clock is monotonic; UI tick delays never grant extra time.
    private func remainingTime() -> Int {
        guard let deadline else { return 0 }
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { return 0 }
        let parts = remaining.components
        return Int(min(45, max(0, parts.seconds + (parts.attoseconds > 0 ? 1 : 0))))
    }

    private func startTimer() {
        timerTask?.cancel()
        let round = acceptedAttempts.begin()
        let expected = generation
        let expectedVisit = visit
        deadline = ContinuousClock.now.advanced(by: .seconds(45))
        timeRemaining = 45
        isRunning = true
        isFinished = false
        timerTask = Task { @MainActor in
            defer {
                if isRunning && generation == expected && visit == expectedVisit &&
                    acceptedAttempts.isActive(round) {
                    // A cancelled/lost current visit cannot leave an old
                    // stopped timer masquerading as a running sprint.
                    retireRound()
                    unavailable = true
                }
            }
            while !Task.isCancelled, isRunning, currentRound(round, generation: expected, visit: expectedVisit) {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard !Task.isCancelled, isRunning,
                      currentRound(round, generation: expected, visit: expectedVisit) else { return }
                timeRemaining = remainingTime()
                if timeRemaining == 0 {
                    finishSprint(round: round, generation: expected, visit: expectedVisit)
                }
            }
        }
    }

    private func submitChoice(_ choice: String, item: FluencyLocalSprintItem, round: UUID, question: Int,
                              generation expected: UUID, visit expectedVisit: UUID?) {
        guard isRunning, currentRound(round, generation: expected, visit: expectedVisit),
              currentItem == item, currentIndex == question, let mode = loadedOrigin?.mode else { return }
        let remaining = remainingTime()
        timeRemaining = remaining
        if remaining == 0 {
            finishSprint(round: round, generation: expected, visit: expectedVisit)
            return
        }
        // Every displayed option and its source must remain the exact known
        // row. No answer can revive a stale learner, mode, or replacement card.
        guard rowsCurrent(item.optionRows, mode: mode) else {
            retireRound()
            unavailable = true
            return
        }
        // The fresh local read above may itself consume the final time.
        timeRemaining = remainingTime()
        if timeRemaining == 0 {
            finishSprint(round: round, generation: expected, visit: expectedVisit)
            return
        }
        guard currentRound(round, generation: expected, visit: expectedVisit),
              acceptedAttempts.accept(round: round, renderedQuestion: question, currentQuestion: currentIndex,
                remaining: timeRemaining, feedbackPending: lastChoiceFeedback != nil,
                validChoice: item.options.contains(where: { $0.utf8.elementsEqual(choice.utf8) })) else { return }
        let ok = choice.utf8.elementsEqual(item.correctAnswer.utf8)
        if ok { correctCount += 1 }
        lastChoiceFeedback = (choice, ok)
        Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            guard !Task.isCancelled, isRunning,
                  currentRound(round, generation: expected, visit: expectedVisit),
                  currentIndex == question else { return }
            lastChoiceFeedback = nil
            currentIndex += 1
            timeRemaining = remainingTime()
            if currentIndex >= items.count || timeRemaining == 0 {
                finishSprint(round: round, generation: expected, visit: expectedVisit)
            }
        }
    }

    private func finishSprint(round: UUID, generation expected: UUID, visit expectedVisit: UUID?) {
        guard isRunning, currentRound(round, generation: expected, visit: expectedVisit),
              acceptedAttempts.finish(round: round, remaining: timeRemaining,
                allAnswered: attemptCount == items.count && !items.isEmpty) != nil else { return }
        isRunning = false
        isFinished = true
        timerTask?.cancel()
        timerTask = nil
        deadline = nil
        lastChoiceFeedback = nil
        // This is a local answer-count/accuracy summary only. Do not write
        // ownerless daily progress, XP, habit credit, or legacy checkpoint.
    }

    private func restartSprint(round: UUID) {
        guard loadedCurrent(), isFinished, acceptedAttempts.roundID == round,
              acceptedAttempts.result != nil, let mode = loadedOrigin?.mode else { return }
        guard rowsCurrent(qualifiedRows, mode: mode) else {
            retireRound()
            unavailable = true
            return
        }
        let newItems = FluencyLocalDeck.build(qualifiedRows)
        guard !newItems.isEmpty else { return }
        // Explicit new round, not Continue. Exact current evidence rechecked.
        items = newItems
        beginLocalRound()
    }
}
