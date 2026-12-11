import SwiftData
import SwiftUI

struct PlacementTestView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings

    @Query private var progress: [FlashcardProgress]

    @State private var questions: [PlacementQuestion] = []
    @State private var currentIndex = 0
    @State private var answers: [PlacementAnswer] = []
    @State private var selectedChoice: String?
    @State private var typedAnswer = ""
    @State private var checkedOutcome: (isCorrect: Bool, revealedTarget: String)?
    @FocusState private var answerFocused: Bool
    @State private var isLoading = true
    @State private var result: PlacementResult?
    @State private var testGeneration = 0

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView()
                } else if let result {
                    resultView(result)
                } else if currentIndex < questions.count {
                    questionView(questions[currentIndex])
                } else {
                    ContentUnavailableView {
                        Label(AppLanguage.localized( "Nothing to practice yet"), systemImage: "sparkles")
                    } actions: {
                        Button(AppLanguage.localized( "Close")) { dismiss() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle(AppLanguage.localized( "Level Test"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                }
                ToolbarItem(placement: .principal) {
                    StudyLanguageMenu(title: AppLanguage.localized( "Level Test"))
                }
            }
        }
        .task {
            await loadQuestions()
        }
        .onChange(of: settings.studyMode) { _, _ in
            Task { await loadQuestions() }
        }
    }

    @ViewBuilder
    private func questionView(_ q: PlacementQuestion) -> some View {
        let clozeData = WordGameEngine.clozePromptAndAnswers(for: q.candidate, studyMode: settings.studyMode)
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 6) {
                    ProgressView(
                        value: Double(currentIndex),
                        total: Double(max(1, questions.count))
                    )
                    HStack {
                        Text("\(currentIndex + 1) / \(questions.count)")
                        Spacer()
                        Text(tierLabel(q.tier))
                            .foregroundStyle(Color.accentColor)
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                }

                if let clozeData {
                    let prompt = clozeData.prompt
                    let acceptedAnswers = clozeData.acceptedAnswers
                    let isLocked = checkedOutcome != nil

                    HStack(spacing: 8) {
                        Image(systemName: "text.cursor")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                        Text(AppLanguage.localized( "Type the missing word to test your level"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.textSecondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(AppTheme.accentSoft.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    VStack(alignment: .leading, spacing: 12) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                if prompt.isCollocation {
                                    tagChip(
                                        text: AppLanguage.localized( "Collocation"),
                                        foreground: .purple,
                                        background: Color.purple.opacity(0.12)
                                    )
                                } else if let pos = q.candidate.pos {
                                    tagChip(
                                        text: pos.label,
                                        foreground: .secondary,
                                        background: Color.secondary.opacity(0.12)
                                    )
                                }
                                if let hintTag = prompt.hintTag, !hintTag.isEmpty {
                                    tagChip(
                                        text: hintTag,
                                        foreground: AppTheme.accent,
                                        background: AppTheme.accentSoft
                                    )
                                }
                                if let topic = q.candidate.topic, !topic.isEmpty {
                                    tagChip(
                                        text: TopicLocalization.displayName(for: topic),
                                        foreground: .secondary,
                                        background: Color.secondary.opacity(0.10)
                                    )
                                }
                            }
                        }

                        placementSentenceText(prompt: prompt)
                            .font(.system(size: 21 * settings.fontScale.multiplier, weight: .medium))
                            .lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Divider()

                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .center, spacing: 8) {
                                let baseLang = settings.studyMode.base
                                langBadge(baseLang.tag, color: baseLang.tagColor)
                                Text(q.candidate.headword)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.primary)
                            }
                            if settings.studyMode == .tjEn {
                                let ruHighlight = prompt.translationRuHighlight?.trimmingCharacters(in: .whitespacesAndNewlines)
                                let ruWord = (ruHighlight?.isEmpty == false ? ruHighlight : nil) ?? q.candidate.previewRu
                                if let ruWord, !ruWord.isEmpty {
                                    HStack(alignment: .center, spacing: 8) {
                                        langBadge("RU", color: Language.russian.tagColor)
                                        Text(ruWord)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .dismissesKeyboardOnTap()

                    if let checkedOutcome {
                        HStack(spacing: 8) {
                            Image(systemName: checkedOutcome.isCorrect ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(checkedOutcome.isCorrect ? .green : .orange)
                            Text(
                                checkedOutcome.isCorrect
                                    ? AppLanguage.localized( "Correct!")
                                    : AppLanguage.localized( "Answer: \(checkedOutcome.revealedTarget)")
                            )
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(checkedOutcome.isCorrect ? .green : .orange)
                            Spacer()
                        }
                        .padding(12)
                        .background(
                            (checkedOutcome.isCorrect ? Color.green : Color.orange).opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    } else {
                        let hasInput = !typedAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        let placeholder = prompt.isCollocation
                            ? AppLanguage.localized( "Type the missing phrase")
                            : AppLanguage.localized( "Type the missing word")

                        VStack(alignment: .leading, spacing: 6) {
                            TextField(
                                "",
                                text: $typedAnswer,
                                prompt: Text(placeholder).foregroundStyle(.tertiary)
                            )
                            .focused($answerFocused)
                            .textFieldStyle(.plain)
                            .font(.system(size: 23 * settings.fontScale.multiplier, weight: .semibold))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit {
                                guard hasInput && !isLocked else { return }
                                submitTypedPlacement(
                                    input: typedAnswer,
                                    target: prompt.target,
                                    acceptedAnswers: acceptedAnswers,
                                    for: q
                                )
                            }
                            .padding(.vertical, 8)

                            Rectangle()
                                .fill(answerFocused ? Color.accentColor : Color.secondary.opacity(0.35))
                                .frame(height: 2)
                                .animation(.easeInOut(duration: 0.15), value: answerFocused)

                            SpecialCharKeyboardBar(targetLanguage: settings.studyMode.partner) { letter in
                                typedAnswer += letter
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { answerFocused = true }
                        .task(id: q.id) {
                            try? await Task.sleep(for: .milliseconds(120))
                            answerFocused = true
                        }

                        if hasInput {
                            Button {
                                submitTypedPlacement(
                                    input: typedAnswer,
                                    target: prompt.target,
                                    acceptedAnswers: acceptedAnswers,
                                    for: q
                                )
                            } label: {
                                Text(AppLanguage.localized( "Check"))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)

                            Button(role: .destructive) {
                                skipClozeQuestion(revealedTarget: prompt.target, for: q)
                            } label: {
                                Text(AppLanguage.localized( "I don't know"))
                                    .font(.subheadline.weight(.medium))
                            }
                            .buttonStyle(.borderless)
                        } else {
                            Button {
                                skipClozeQuestion(revealedTarget: prompt.target, for: q)
                            } label: {
                                Text(AppLanguage.localized( "I don't know"))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            LanguageTag(language: settings.studyMode.base)
                            if let pos = q.candidate.pos {
                                Text(pos.label)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        Text(q.candidate.headword)
                            .font(.system(size: 32 * settings.fontScale.multiplier, weight: .bold))
                            .minimumScaleFactor(0.75)
                        Text(AppLanguage.localized( "Choose the matching meaning"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                    VStack(spacing: 10) {
                        ForEach(q.choices, id: \.self) { choice in
                            Button {
                                pick(choice: choice, for: q)
                            } label: {
                                HStack {
                                    Text(choice)
                                        .font(.body.weight(.medium))
                                        .multilineTextAlignment(.leading)
                                    Spacer()
                                }
                                .padding()
                                .frame(maxWidth: .infinity)
                                .background(
                                    choiceBg(choice: choice, correct: q.candidate.preview),
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(selectedChoice != nil)
                        }
                    }

                    Button(role: .destructive) {
                        skipUnknown(for: q)
                    } label: {
                        Text(AppLanguage.localized( "I don't know"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(selectedChoice != nil)
                }
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func placementSentenceText(prompt: ClozePrompt) -> Text {
        let blankText: Text
        if let checkedOutcome {
            blankText = Text(checkedOutcome.isCorrect ? typedAnswer.trimmingCharacters(in: .whitespacesAndNewlines) : checkedOutcome.revealedTarget)
                .fontWeight(.bold)
                .foregroundColor(checkedOutcome.isCorrect ? .green : .orange)
        } else {
            let display = typedAnswer.isEmpty ? "_____" : typedAnswer
            blankText = Text(display)
                .fontWeight(.bold)
                .foregroundColor(AppTheme.accent)
                .underline(true, color: AppTheme.accent)
        }
        return Text(prompt.prefix) + blankText + Text(prompt.suffix)
    }

    private func langBadge(_ code: String, color: Color) -> some View {
        Text(code)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func tagChip(text: String, foreground: Color, background: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(background, in: Capsule())
    }

    @ViewBuilder
    private func resultView(_ res: PlacementResult) -> some View {
        ScrollView {
            VStack(spacing: 20) {
                Text(res.cefrLevel.rawValue)
                    .font(.system(size: 46, weight: .heavy, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(.white)
                    .frame(width: 96, height: 96)
                    .background(Color.accentColor, in: Circle())
                    .padding(.top, 12)

                VStack(spacing: 6) {
                    Text(res.cefrLevel.title)
                        .font(.title.bold())
                    Text("\(res.correctCount) / \(res.totalCount) \(AppLanguage.localized( "correct"))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 12) {
                    VStack(spacing: 4) {
                        Text(String(format: "%.1f%%", res.textRecognitionPercent))
                            .font(.title2.bold())
                            .foregroundStyle(.green)
                        Text(AppLanguage.localized( "Text recognized"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    VStack(spacing: 4) {
                        Text("~\(res.estimatedKnownWords)")
                            .font(.title2.bold())
                            .foregroundStyle(Color.accentColor)
                        Text(AppLanguage.localized( "Known words"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                Text(AppLanguage.localized( "Your Smart Mix will now prioritize vocabulary tailored to your level."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                VStack(spacing: 10) {
                    Button {
                        dismiss()
                    } label: {
                        Text(AppLanguage.localized( "Start Learning at My Level"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    ShareCardButton(content: .placement(res), prominent: true)

                    Button {
                        Task { await loadQuestions() }
                    } label: {
                        Text(AppLanguage.localized( "Retake Test"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.top, 8)
            }
            .padding(24)
        }
    }

    private func tierLabel(_ tier: Int) -> String {
        switch tier {
        case 1: return AppLanguage.localized( "Core")
        case 2: return AppLanguage.localized( "Everyday")
        case 3: return AppLanguage.localized( "Intermediate")
        default: return AppLanguage.localized( "Advanced")
        }
    }

    private func choiceBg(choice: String, correct: String) -> Color {
        guard let selectedChoice else { return Color.secondary.opacity(0.12) }
        if choice == correct { return Color.green.opacity(0.22) }
        if choice == selectedChoice { return Color.red.opacity(0.22) }
        return Color.secondary.opacity(0.08)
    }

    private func loadQuestions() async {
        testGeneration += 1
        isLoading = true
        currentIndex = 0
        answers = []
        selectedChoice = nil
        typedAnswer = ""
        checkedOutcome = nil
        result = nil
        let pool = (try? await repository.placementPool(mode: settings.studyMode)) ?? []
        questions = WordGameEngine.buildPlacementQuestions(pool: pool)
        isLoading = false
    }

    private func submitTypedPlacement(
        input: String,
        target: String,
        acceptedAnswers: [String],
        for question: PlacementQuestion
    ) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, checkedOutcome == nil else { return }
        KeyboardDismisser.dismiss()
        let isCorrect = WordGameEngine.checkTypedAnswer(
            input: trimmed,
            target: target,
            acceptedAnswers: acceptedAnswers
        ) == .exact
        checkedOutcome = (isCorrect, target)
        scheduleAdvanceAfterCheck(for: question, isCorrect: isCorrect)
    }

    private func skipClozeQuestion(revealedTarget: String, for question: PlacementQuestion) {
        guard checkedOutcome == nil else { return }
        KeyboardDismisser.dismiss()
        checkedOutcome = (false, revealedTarget)
        scheduleAdvanceAfterCheck(for: question, isCorrect: false)
    }

    private func scheduleAdvanceAfterCheck(for question: PlacementQuestion, isCorrect: Bool) {
        let gen = testGeneration
        Task {
            try? await Task.sleep(for: .milliseconds(900))
            guard testGeneration == gen,
                  currentIndex < questions.count,
                  questions[currentIndex].id == question.id else { return }
            recordAndAdvance(question: question, isCorrect: isCorrect)
        }
    }

    private func pick(choice: String, for question: PlacementQuestion) {
        selectedChoice = choice
        let isCorrect = choice == question.candidate.preview
        let gen = testGeneration
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard testGeneration == gen,
                  currentIndex < questions.count,
                  questions[currentIndex].id == question.id else { return }
            recordAndAdvance(question: question, isCorrect: isCorrect)
        }
    }

    private func skipUnknown(for question: PlacementQuestion) {
        recordAndAdvance(question: question, isCorrect: false)
    }

    private func recordAndAdvance(question: PlacementQuestion, isCorrect: Bool) {
        answers.append(PlacementAnswer(question: question, isCorrect: isCorrect))
        selectedChoice = nil
        typedAnswer = ""
        checkedOutcome = nil
        if currentIndex + 1 < questions.count {
            currentIndex += 1
        } else {
            finishTest()
        }
    }

    private func finishTest() {
        let evaluated = WordGameEngine.evaluatePlacement(answers: answers)
        settings.applyPlacement(evaluated)

        let now = Date.now
        let future = now.addingTimeInterval(180 * WordGameEngine.daySeconds)
        let byId = Dictionary(uniqueKeysWithValues: progress.map { ($0.entryId, $0) })

        for ans in answers {
            let card = ans.question.candidate
            if ans.isCorrect {
                if let existing = byId[card.entryId] {
                    existing.isKnownSkipped = true
                    existing.masteryStage = 4
                    existing.stabilityDays = 180
                    existing.lastReviewedAt = now
                    existing.nextReviewAt = future
                } else {
                    modelContext.insert(FlashcardProgress(
                        entryId: card.entryId,
                        lang: card.language.rawValue,
                        headword: card.headword,
                        preview: card.preview,
                        repetitions: 1,
                        intervalDays: 180,
                        easeFactor: 2.5,
                        nextReviewAt: future,
                        masteryStage: 4,
                        stabilityDays: 180,
                        lapses: 0,
                        lastReviewedAt: now,
                        isKnownSkipped: true
                    ))
                }
            } else {
                // Queue missed words from the placement test right away for practice (even on retake)
                if let existing = byId[card.entryId] {
                    existing.isKnownSkipped = false
                    existing.masteryStage = 0
                    existing.stabilityDays = 0.25
                    existing.lapses += 1
                    existing.lastReviewedAt = existing.lastReviewedAt ?? now
                    existing.nextReviewAt = now
                } else {
                    modelContext.insert(FlashcardProgress(
                        entryId: card.entryId,
                        lang: card.language.rawValue,
                        headword: card.headword,
                        preview: card.preview,
                        repetitions: 0,
                        intervalDays: 0,
                        easeFactor: 2.5,
                        nextReviewAt: now,
                        masteryStage: 0,
                        stabilityDays: 0.25,
                        lapses: 1,
                        lastReviewedAt: now,
                        isKnownSkipped: false
                    ))
                }
            }
        }
        try? modelContext.save()
        settings.refreshStats(for: settings.activeProfile.id, context: modelContext)
        result = evaluated
    }
}
