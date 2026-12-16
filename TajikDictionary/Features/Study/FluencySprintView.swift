import SwiftData
import SwiftUI

struct FluencySprintView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings

    @Query private var flashcards: [FlashcardProgress]
    @Query private var dailyLogs: [DailyStudyLog]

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
    @State private var attemptCount = 0
    @State private var isRunning = false
    @State private var isFinished = false
    @State private var isLoading = true
    @State private var lastChoiceFeedback: (choice: String, isCorrect: Bool)?
    @State private var timerTask: Task<Void, Never>?

    private var currentItem: SprintItem? {
        guard !items.isEmpty else { return nil }
        return items[currentIndex % items.count]
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                if isLoading {
                    ProgressView("Preparing 45s Fluency Sprint…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if isFinished {
                    sprintSummaryView
                } else if let item = currentItem {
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
                                submitChoice(option, item: item)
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
                        timerTask?.cancel()
                        dismiss()
                    }
                }
            }
            .task {
                await loadSprintItems()
            }
            .onDisappear {
                timerTask?.cancel()
            }
        }
    }

    private var sprintSummaryView: some View {
        let wpm = Int((Double(correctCount) / 0.75).rounded())
        let accuracy = attemptCount > 0 ? Int((Double(correctCount) / Double(attemptCount) * 100.0).rounded()) : 0
        return VStack(spacing: 20) {
            Spacer()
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

            Button {
                restartSprint()
            } label: {
                Text("Run Another 45s Sprint")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.adaptiveBorderedProminent)
            .controlSize(.large)

            Button("Done") {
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
        items = built
        if !built.isEmpty {
            startTimer()
        }
    }

    private func startTimer() {
        timerTask?.cancel()
        timeRemaining = 45
        isRunning = true
        isFinished = false
        timerTask = Task { @MainActor in
            while isRunning && timeRemaining > 0 && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled && isRunning else { break }
                timeRemaining = max(0, timeRemaining - 1)
                if timeRemaining == 0 {
                    finishSprint()
                }
            }
        }
    }

    private func submitChoice(_ choice: String, item: SprintItem) {
        let ok = choice == item.correctAnswer
        attemptCount += 1
        if ok { correctCount += 1 }
        lastChoiceFeedback = (choice, ok)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            lastChoiceFeedback = nil
            currentIndex += 1
        }
    }

    private func finishSprint() {
        isRunning = false
        isFinished = true
        timerTask?.cancel()

        let now = Date.now
        let dk = WordGameEngine.dateKey(for: now)
        let xp = max(5, correctCount * 3)
        if let today = dailyLogs.first(where: { $0.dateKey == dk }) {
            today.xpEarned += xp
            today.studySeconds += 45
        } else {
            modelContext.insert(DailyStudyLog(
                dateKey: dk,
                wordsReviewed: 0,
                wordsLearned: 0,
                xpEarned: xp,
                roundsCompleted: 1,
                studySeconds: 45,
                correctReviews: correctCount
            ))
        }
        try? modelContext.save()
        settings.refreshStats(for: settings.activeProfile.id, context: modelContext)
    }

    private func restartSprint() {
        correctCount = 0
        attemptCount = 0
        currentIndex = 0
        items.shuffle()
        startTimer()
    }
}
