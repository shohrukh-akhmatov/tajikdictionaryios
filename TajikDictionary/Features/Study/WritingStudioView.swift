import SwiftUI
import SwiftData

struct WritingPrompt: Identifiable {
    let id: String
    let level: String
    let title: String
    let promptText: String
    let targetWords: [String]
}

struct WritingStudioView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Query private var flashcards: [FlashcardProgress]

    @State private var selectedLevel = "B1"
    @State private var userText = ""
    @State private var analysisResult: WritingAnalysisResult?
    @State private var isAnalyzing = false
    @State private var analysisTask: Task<Void, Never>?
    @State private var timerRemaining = 60
    @State private var timerActive = false
    @State private var timerTask: Task<Void, Never>?
    @State private var sessionId = UUID().uuidString
    @State private var creditedWords: [String] = []

    private var dueWords: [String] {
        let now = Date.now
        return flashcards
            .filter { !$0.isKnownSkipped && $0.nextReviewAt <= now }
            .prefix(5)
            .map(\.headword)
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
        if settings.plusActive {
            studio
        } else {
            StudyLockScreen(message: "Unlock Writing Studio, timed prompts and offline feedback.")
        }
    }

    private var studio: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Picker("Level", selection: $selectedLevel) {
                        Text("A2").tag("A2")
                        Text("B1").tag("B1")
                        Text("IELTS").tag("IELTS")
                    }
                    .pickerStyle(.segmented)
                    .disabled(analysisResult != nil)

                    if !dueWords.isEmpty {
                        AppCard(backgroundColor: AppTheme.accentSoft) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Label("Use Your Due Words (60s Sprint)", systemImage: "clock.arrow.circlepath")
                                        .font(.headline)
                                        .foregroundStyle(AppTheme.accent)
                                    Spacer()
                                    Button {
                                        toggleTimer()
                                    } label: {
                                        Text(timerActive ? "\(timerRemaining)s · Stop" : (timerRemaining < 60 ? "Resume \(timerRemaining)s" : "Start 60s"))
                                            .font(.caption.monospacedDigit().bold())
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(timerActive ? Color.orange.opacity(0.2) : AppTheme.card, in: Capsule())
                                    }
                                    .buttonStyle(.adaptivePlain)
                                    .disabled(analysisResult != nil)
                                }

                                Text("FSRS queue words turn green as you write them:")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)

                                FlowLayout(spacing: 6) {
                                    ForEach(dueWords, id: \.self) { word in
                                        let used = userText.lowercased().contains(word.lowercased())
                                        Text(word)
                                            .font(.caption.bold())
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(used ? Color.green.opacity(0.2) : AppTheme.card, in: Capsule())
                                            .foregroundStyle(used ? .green : AppTheme.textPrimary)
                                    }
                                }
                            }
                            .padding(14)
                        }
                    }

                    AppCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(activePrompt.title)
                                .font(.title3.bold())
                            Text(activePrompt.promptText)
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)

                            FlowLayout(spacing: 6) {
                                ForEach(activePrompt.targetWords, id: \.self) { w in
                                    let used = userText.lowercased().contains(w.lowercased())
                                    Text(w)
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(used ? Color.green.opacity(0.18) : AppTheme.cardSubtle, in: Capsule())
                                        .foregroundStyle(used ? .green : AppTheme.textSecondary)
                                }
                            }
                        }
                        .padding(14)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        TextEditor(text: $userText)
                        .disabled(analysisResult != nil)
                            .frame(minHeight: 160)
                            .padding(8)
                            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.border))

                        let words = userText.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
                        HStack {
                            Text("Word count: \(words)")
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                            Spacer()
                            if timerRemaining == 0 {
                                Text("Time up — submit whenever ready!")
                                    .font(.caption.bold())
                                    .foregroundStyle(.orange)
                            }
                        }
                    }

                    Button {
                        evaluateWriting()
                    } label: {
                        HStack(spacing: 8) {
                            if isAnalyzing {
                                ProgressView().controlSize(.small)
                            }
                            Text("Check Grammar & Award FSRS Credit")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .controlSize(.large)
                    .disabled(isAnalyzing || analysisResult != nil || userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let result = analysisResult {
                        AppCard(backgroundColor: Color.blue.opacity(0.08)) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Label("Offline Coach Score: \(String(format: "%.1f", result.scoreOutOfTen))/10", systemImage: "checkmark.seal.fill")
                                        .font(.headline)
                                        .foregroundStyle(.blue)
                                    Spacer()
                                    Text("\(result.wordCount) words")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }

                                Text(result.summary)
                                    .font(.subheadline)

                                if !creditedWords.isEmpty {
                                    Text("FSRS Production credit +20 XP awarded for: \(creditedWords.joined(separator: ", "))")
                                        .font(.caption.bold())
                                        .foregroundStyle(.green)
                                }

                                ForEach(result.issues) { issue in
                                    Divider()
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("\"\(issue.snippet)\"")
                                            .font(.caption.bold())
                                            .foregroundStyle(.orange)
                                        Text(issue.suggestion)
                                            .font(.caption)
                                        Text(issue.explanation)
                                            .font(.caption2)
                                            .foregroundStyle(AppTheme.textSecondary)
                                        NavigationLink {
                                            GrammarTopicLessonView(topicId: issue.grammarTopicId, repository: GrammarRepository())
                                        } label: {
                                            Label("Practice \(issue.grammarTopicId)", systemImage: "arrow.right.circle")
                                                .font(.caption2.bold())
                                                .foregroundStyle(AppTheme.accent)
                                        }
                                    }
                                }
                            }
                            .padding(16)
                        }
                    }
                }
                .padding()
            }
            .background(AppTheme.background)
            .navigationTitle("Writing Studio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .onDisappear {
                timerTask?.cancel()
                analysisTask?.cancel()
            }
        }
    }

    private func toggleTimer() {
        if timerActive {
            timerActive = false
            timerTask?.cancel()
            return
        }
        if timerRemaining == 0 {
            timerRemaining = 60
        }
        timerActive = true
        timerTask?.cancel()
        timerTask = Task { @MainActor in
            while timerActive && timerRemaining > 0 && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled && timerActive else { break }
                timerRemaining = max(0, timerRemaining - 1)
                if timerRemaining == 0 {
                    timerActive = false
                }
            }
        }
    }

    private func evaluateWriting() {
        guard !isAnalyzing, analysisResult == nil else { return }
        timerActive = false
        timerTask?.cancel()

        let textSnapshot = userText
        let dueSnapshot = dueWords
        let targetSnapshot = activePrompt.targetWords
        let promptId = activePrompt.id
        isAnalyzing = true

        analysisTask = Task { @MainActor in
            let result = await WritingAnalyzer.analyzeAsync(
                text: textSnapshot,
                dueWords: dueSnapshot,
                targetWords: targetSnapshot
            )
            guard !Task.isCancelled else {
                isAnalyzing = false
                return
            }
            isAnalyzing = false
            analysisTask = nil
            analysisResult = result
            applyWritingEvaluation(result: result, promptId: promptId)
        }
    }

    private func applyWritingEvaluation(result: WritingAnalysisResult, promptId: String) {
        let now = Date.now
        var updatedHeadwords: [String] = []
        for word in result.usedDueWords {
            guard let card = flashcards.first(where: { $0.headword.caseInsensitiveCompare(word) == .orderedSame }) else {
                continue
            }
            let currentFsrs = FsrsState(
                stabilityDays: card.stabilityDays,
                difficulty: card.difficulty,
                reps: card.repetitions,
                lapses: card.lapses,
                vocabState: VocabState(rawValue: card.vocabState) ?? .learning,
                recognitionReps: card.recognitionReps,
                productionReps: card.productionReps,
                contextReps: card.contextReps,
                listeningReps: card.listeningReps,
                formReps: card.formReps,
                collocationReps: card.collocationReps,
                calibratedGuesses: card.calibratedGuesses,
                overconfidentErrors: card.overconfidentErrors
            )
            let elapsed = card.lastReviewedAt.map { max(0.0, now.timeIntervalSince($0) / FsrsScheduler.daySeconds) } ?? 0.0
            let scheduled = FsrsScheduler.review(
                current: currentFsrs,
                rating: .good,
                elapsedDays: elapsed,
                now: now,
                context: ReviewContext(skill: .production, isFormPrompt: true)
            )
            card.stabilityDays = scheduled.state.stabilityDays
            card.difficulty = scheduled.state.difficulty
            card.repetitions = scheduled.state.reps
            card.lapses = scheduled.state.lapses
            card.intervalDays = max(1, scheduled.intervalDays)
            card.nextReviewAt = scheduled.nextReviewAt
            card.lastReviewedAt = now
            card.vocabState = scheduled.state.vocabState.rawValue
            card.productionReps = scheduled.state.productionReps
            card.formReps = scheduled.state.formReps
            updatedHeadwords.append(card.headword)
        }
        creditedWords = updatedHeadwords

        for issue in result.issues {
            settings.recordErrorEvent(
                context: modelContext,
                category: "writing:\(issue.grammarTopicId)",
                source: "writing_studio",
                itemId: promptId,
                sessionId: sessionId,
                expectedText: issue.suggestion,
                actualText: issue.snippet
            )
        }

        let dk = WordGameEngine.dateKey(for: now)
        let xp = 10 + (updatedHeadwords.count * 10)
        if let today = try? DailyStudyLog.forDay(dk, in: modelContext) {
            today.xpEarned += xp
            today.wordsReviewed += updatedHeadwords.count
            today.correctReviews += updatedHeadwords.count
            today.studySeconds += 60
            today.roundsCompleted += 1
        }
        try? modelContext.save()
        settings.refreshStats(for: settings.activeProfile.id, context: modelContext)
    }
}
