import Foundation
import SwiftData
import SwiftUI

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
        guard isActive(round), renderedQuestion == currentQuestion,
              remaining > 0, !feedbackPending, validChoice else { return false }
        count += 1
        return true
    }

    mutating func finish(round: UUID, remaining: Int) -> End? {
        guard isActive(round), remaining == 0 else { return nil }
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

struct FluencySprintView: View {
    var initialCheckpointData: Data? = nil
    var expectedStoreIncarnation: String? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings

    @Query private var flashcards: [FlashcardProgress]

    private struct SprintItem: Identifiable {
        let id: Int64
        let prompt: String
        let correctAnswer: String
        let options: [String]
    }

    @State private var items: [SprintItem] = []
    @State private var currentIndex = 0
    @State private var timeRemaining = 45
    @State private var correctCount = 0
    @State private var acceptedAttempts = FluencySprintAcceptedAttempts()
    private var attemptCount: Int { acceptedAttempts.count }
    @State private var isRunning = false
    @State private var isFinished = false
    @State private var isLoading = true
    @State private var awaitingLaunch = false
    @State private var completedItemIDs: [Int64] = []
    @State private var lastChoiceFeedback: (choice: String, isCorrect: Bool)?
    @State private var timerTask: Task<Void, Never>?

    private var currentStoreIncarnation: String {
        expectedStoreIncarnation ?? settings.fluencyStoreIncarnation(for: settings.activeProfileId)
    }

    private var launchAction: FluencySprintLaunchAction {
        FluencySprintLaunchAction.resolve(
            checkpointData: initialCheckpointData,
            expectedOwnerID: settings.activeProfileId,
            expectedStoreIncarnation: currentStoreIncarnation
        )
    }

    private var currentItem: SprintItem? {
        guard !items.isEmpty else { return nil }
        return items[currentIndex % items.count]
    }

    var body: some View {
        let renderedRound = acceptedAttempts.roundID
        let renderedQuestion = currentIndex
        return NavigationStack {
            VStack(spacing: 18) {
                if isLoading {
                    ProgressView("Preparing 45s Fluency Sprint…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if isFinished, let renderedRound, let result = acceptedAttempts.result {
                    sprintSummaryView(round: renderedRound, result: result)
                } else if awaitingLaunch, !items.isEmpty {
                    sprintLaunchGateView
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
                                submitChoice(option, item: item, round: renderedRound, question: renderedQuestion)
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
                        systemImage: "hare.fill",
                        description: Text("Learn at least 4 words first to unlock your 45-second speed sprint.")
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
                        retireRound()
                        dismiss()
                    }
                }
            }
            .task {
                await loadSprintItems()
            }
            .onDisappear {
                retireRound()
            }
        }
    }

    private func sprintSummaryView(round: UUID, result: FluencySprintAcceptedAttempts.End) -> some View {
        let wpm = Int((Double(correctCount) / 0.75).rounded())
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
                        statColumn(title: "Correct", value: "\(correctCount)")
                        Divider().frame(height: 40)
                        statColumn(title: "Words/Min", value: "\(wpm)")
                        Divider().frame(height: 40)
                        statColumn(title: "Accuracy", value: "\(accuracy)%")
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
                guard acceptedAttempts.roundID == round, acceptedAttempts.result != nil else { return }
                retireRound()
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

    @MainActor
    private func loadSprintItems() async {
        isLoading = true
        defer { isLoading = false }

        var pool: [(id: Int64, word: String, meaning: String)] = flashcards
            .filter { ($0.masteryStage >= 2 || $0.repetitions >= 2 || $0.isKnownSkipped) && !$0.headword.isEmpty && !$0.preview.isEmpty }
            .map { ($0.entryId, $0.headword, $0.preview) }

        if pool.count < 8,
           let candidates = try? await repository?.learningCandidates(mode: settings.studyMode, limit: 30) {
            let existingIds = Set(pool.map(\.id))
            for c in candidates where !existingIds.contains(c.entryId) && !c.preview.isEmpty {
                pool.append((c.entryId, c.headword, c.preview))
            }
        }

        let uniqueMeanings = Array(Set(pool.map(\.meaning)))
        guard uniqueMeanings.count >= 4 else {
            items = []
            return
        }

        let built: [SprintItem] = pool.shuffled().prefix(25).map { entry in
            let distractors = uniqueMeanings
                .filter { $0.caseInsensitiveCompare(entry.meaning) != .orderedSame }
                .shuffled()
                .prefix(3)
            let opts = (Array(distractors) + [entry.meaning]).shuffled()
            return SprintItem(id: entry.id, prompt: entry.word, correctAnswer: entry.meaning, options: opts)
        }
        guard !Task.isCancelled else { return }
        items = built
        if !built.isEmpty {
            awaitingLaunch = true
        }
    }

    private var sprintLaunchGateView: some View {
        let action = launchAction
        return VStack(spacing: 16) {
            Spacer()
            Image(systemName: "hare.fill")
                .font(.system(size: 52))
                .foregroundStyle(AppTheme.accent)
            Text("45s Fluency Sprint")
                .font(.title2.bold())
            if case .resume = action {
                Text(AppLanguage.localized("Checkpoint ready"))
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            Button(
                action == .start
                    ? AppLanguage.localized("Start")
                    : AppLanguage.localized("Continue")
            ) {
                beginFromLaunchAction(action)
            }
            .buttonStyle(.adaptiveBorderedProminent)
            .controlSize(.large)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func beginFromLaunchAction(_ action: FluencySprintLaunchAction) {
        awaitingLaunch = false
        correctCount = 0
        lastChoiceFeedback = nil
        if case .resume(let checkpoint) = action,
           checkpoint.matchesOwner(ownerID: settings.activeProfileId, storeIncarnation: currentStoreIncarnation) {
            completedItemIDs = checkpoint.completedIDs
            let completed = Set(checkpoint.completedIDs)
            let remainingItems = items.filter { !completed.contains($0.id) }
            if !remainingItems.isEmpty {
                items = remainingItems
            }
            currentIndex = min(max(0, checkpoint.stageIndex), max(0, items.count - 1))
        } else {
            completedItemIDs = []
            currentIndex = 0
        }
        startTimer()
    }

    private func retireRound() {
        acceptedAttempts.retire()
        isRunning = false
        timerTask?.cancel()
    }

    private func startTimer() {
        timerTask?.cancel()
        let round = acceptedAttempts.begin()
        timeRemaining = 45
        isRunning = true
        isFinished = false
        timerTask = Task { @MainActor in
            while isRunning && timeRemaining > 0 && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, isRunning, acceptedAttempts.isActive(round) else { break }
                timeRemaining = max(0, timeRemaining - 1)
                if timeRemaining == 0 {
                    finishSprint(round: round)
                }
            }
        }
    }

    private func submitChoice(_ choice: String, item: SprintItem, round: UUID, question: Int) {
        guard isRunning, currentItem?.id == item.id,
              acceptedAttempts.accept(
                round: round, renderedQuestion: question, currentQuestion: currentIndex,
                remaining: timeRemaining, feedbackPending: lastChoiceFeedback != nil,
                validChoice: currentItem?.options.contains(choice) == true
              ) else { return }
        let ok = choice == item.correctAnswer
        if ok { correctCount += 1 }
        lastChoiceFeedback = (choice, ok)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, isRunning, acceptedAttempts.isActive(round),
                  currentIndex == question else { return }
            lastChoiceFeedback = nil
            currentIndex += 1
            if item.id > 0 && !completedItemIDs.contains(item.id) {
                completedItemIDs.append(item.id)
            }
            let checkpoint = FluencySprintCheckpoint(
                ownerID: settings.activeProfileId,
                storeIncarnation: currentStoreIncarnation,
                stageIndex: currentIndex,
                completedIDs: completedItemIDs,
                updatedAt: .now,
                isConfirmed: true
            )
            settings.saveFluencyCheckpointData(checkpoint.encodedConfirmed(), for: settings.activeProfileId)
        }
    }

    private func finishSprint(round: UUID) {
        guard isRunning, let result = acceptedAttempts.finish(round: round, remaining: timeRemaining) else { return }
        isRunning = false
        isFinished = true
        timerTask?.cancel()
        settings.saveFluencyCheckpointData(nil, for: settings.activeProfileId)
        guard result == .answered else { return }

        let now = Date.now
        let dk = WordGameEngine.dateKey(for: now)
        let xp = max(5, correctCount * 3)
        if let today = try? DailyStudyLog.forDay(dk, in: modelContext) {
            today.xpEarned += xp
            today.studySeconds += 45
            today.roundsCompleted += 1
            today.wordsReviewed += attemptCount
            today.correctReviews += correctCount
        }
        try? modelContext.save()
        settings.refreshStats(for: settings.activeProfile.id, context: modelContext)
    }

    private func restartSprint(round: UUID) {
        guard isFinished, acceptedAttempts.roundID == round, acceptedAttempts.result != nil else { return }
        correctCount = 0
        currentIndex = 0
        completedItemIDs = []
        lastChoiceFeedback = nil
        items.shuffle()
        startTimer()
    }
}
