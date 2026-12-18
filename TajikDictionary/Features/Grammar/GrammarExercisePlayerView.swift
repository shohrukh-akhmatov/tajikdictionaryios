import SwiftData
import SwiftUI

enum GrammarExerciseSummaryState: Equatable {
    case notFinished
    case invalid
    case unscoredManualPractice(items: [GrammarItem])
    case scored(
        scorePct: Int,
        correctAuto: Int,
        totalAuto: Int,
        passThresholdPct: Int,
        passed: Bool,
        isTest: Bool,
        testScope: String,
        showContinueAnyway: Bool
    )
}

func evaluateGrammarExerciseSummary(
    finished: Bool,
    isTest: Bool,
    testScope: String,
    passMark: Double,
    items: [GrammarItem],
    gradedItems: [Int: Bool],
    priorConsecutiveFails: Int
) -> GrammarExerciseSummaryState {
    guard finished else { return .notFinished }
    guard !items.isEmpty else { return .invalid }

    let autoIndices = items.indices.filter { items[$0].type.isAutoGraded }
    if autoIndices.isEmpty {
        let validManualPractice = !isTest && testScope == "practice" && items.allSatisfy {
            $0.type == .freeWrite &&
            !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !$0.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return validManualPractice ? .unscoredManualPractice(items: items) : .invalid
    }

    let totalAuto = autoIndices.count
    let correctAuto = autoIndices.filter { gradedItems[$0] == true }.count
    let scorePct = (correctAuto * 100) / totalAuto
    let passed = (Double(correctAuto) / Double(totalAuto)) >= passMark
    let passThresholdPct = Int(passMark * 100)
    let showContinueAnyway = testScope == "topic" && !passed && (priorConsecutiveFails + 1) >= 2
    return .scored(
        scorePct: scorePct,
        correctAuto: correctAuto,
        totalAuto: totalAuto,
        passThresholdPct: passThresholdPct,
        passed: passed,
        isTest: isTest,
        testScope: testScope,
        showContinueAnyway: showContinueAnyway
    )
}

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
    var priorConsecutiveFails: Int = 0
    let items: [GrammarItem]
}

private struct GrammarExerciseLoadRequest: Hashable {
    let repository: ObjectIdentifier
    let scope: String
    let target: String
    let shuffleSeed: Int
    let retry: UUID
    let supportsEnglish: Bool
}

private struct GrammarExerciseLoadSnapshot {
    let request: GrammarExerciseLoadRequest
    let session: LoadedGrammarSession?
}

private enum GrammarExerciseLoadPhase {
    case loading
    case available(LoadedGrammarSession)
    case unavailable
}

struct GrammarExercisePlayerView: View {
    let repository: GrammarRepository
    let scopeType: String
    let targetId: String

    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var coinRecords: [CoinTransactionRecord]

    @State private var shuffleSeed = 0
    @State private var retryLoad = UUID()
    @State private var completedLoad: GrammarExerciseLoadSnapshot?
    @State private var sessionId = UUID().uuidString
    @State private var currentIndex = 0
    @State private var textAnswer = ""
    @State private var blankAnswers: [String] = []
    @State private var activeBlankIndex = 0
    @FocusState private var focusedBlankIndex: Int?
    @State private var orderedIndices: [Int] = []
    @State private var selectedLeft: String?
    @State private var matchedPairs: [String: String] = [:]
    @State private var rubricChecks: [Int: Bool] = [:]
    @State private var showModelAnswer = false
    @State private var coachResponse: AiAssistantResponse?
    @State private var coachLoading = false
    @State private var hintTier = 0
    @State private var lastGrade: GrammarGradeResult?
    @State private var appealed = false
    @State private var gradedItems: [Int: Bool] = [:]
    @State private var missedByIndex: [Int: String] = [:]
    @State private var appealedIndices: Set<Int> = []
    @State private var confidenceByIndex: [Int: String] = [:]
    @State private var submittedByIndex: [Int: String] = [:]
    @State private var finished = false
    @State private var remediationTopic: GrammarTopicLaunch?

    private var coinBalance: Int {
        coinRecords.filter { $0.status != "reversed" && $0.status != "rejected" }.reduce(0) { $0 + $1.amount }
    }

    private var loadRequest: GrammarExerciseLoadRequest {
        GrammarExerciseLoadRequest(
            repository: ObjectIdentifier(repository),
            scope: scopeType,
            target: targetId,
            shuffleSeed: shuffleSeed,
            retry: retryLoad,
            supportsEnglish: settings.studyMode.supportsEnglishPractice
        )
    }

    private var loadPhase: GrammarExerciseLoadPhase {
        guard let completedLoad, completedLoad.request == loadRequest else { return .loading }
        guard let session = completedLoad.session else { return .unavailable }
        return .available(session)
    }

    private var navTitle: String {
        guard case let .available(session) = loadPhase else { return AppLanguage.localized("Grammar Practice") }
        if session.fsrsMode == "interleaved" {
            return AppLanguage.localized("Interleaved FSRS Grammar Review")
        }
        if session.fsrsMode == "single" {
            return String(format: AppLanguage.localized("FSRS Review · %@"), session.title)
        }
        return session.title
    }

    var body: some View {
        let request = loadRequest
        return NavigationStack {
            Group {
                if !settings.studyMode.supportsEnglishPractice {
                    ContentUnavailableView("English grammar only", systemImage: "text.book.closed",
                                           description: Text("Russian grammar exercises are not available yet."))
                } else {
                    switch loadPhase {
                    case .loading:
                        ProgressView(AppLanguage.localized("Loading exercises…"))
                    case let .available(session):
                        if finished {
                            summaryView(session: session)
                        } else {
                            exerciseView(session: session)
                        }
                    case .unavailable:
                        ContentUnavailableView {
                            Label(AppLanguage.localized("Grammar exercise unavailable"), systemImage: "text.book.closed")
                        } description: {
                            Text(AppLanguage.localized("This exercise could not be loaded."))
                        } actions: {
                            Button(AppLanguage.localized("Retry grammar exercise")) { retryLoad = UUID() }
                                .buttonStyle(.adaptiveBordered)
                        }
                    }
                }
            }
            .background(AppTheme.background)
            .navigationTitle(navTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.localized("Close")) { dismiss() }
                }
            }
            .task(id: request) {
                loadSession(for: request)
            }
            .sheet(item: $remediationTopic) { launch in
                NavigationStack {
                    GrammarTopicLessonView(
                        topicId: launch.topicId,
                        repository: repository,
                        initialStep: launch.step
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func exerciseView(session: LoadedGrammarSession) -> some View {
        let item = session.items[currentIndex]
        let activeTopicId = session.itemTopicIds[currentIndex] ?? session.targetId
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

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(String(format: AppLanguage.localized("Item %d of %d"), currentIndex + 1, session.items.count))
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Text(
                        session.fsrsMode == "interleaved"
                            ? String(format: AppLanguage.localized("Topic: %@"), activeTopicId)
                            : item.type.rawValue.replacingOccurrences(of: "_", with: " ").uppercased()
                    )
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(AppTheme.accent)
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

                        itemInputView(item: item, session: session, activeTopicId: activeTopicId, activeKeyPointsMd: activeKeyPointsMd)

                        if lastGrade == nil && item.type.isAutoGraded {
                            let selectedConf = confidenceByIndex[currentIndex]
                            VStack(alignment: .leading, spacing: 4) {
                                Text(AppLanguage.localized("How sure are you? (optional)"))
                                    .font(.caption2)
                                    .foregroundStyle(AppTheme.textSecondary)
                                HStack(spacing: 8) {
                                    ForEach([
                                        ("certain", AppLanguage.localized("Certain")),
                                        ("unsure", AppLanguage.localized("Unsure")),
                                        ("guessed", AppLanguage.localized("Guessed")),
                                    ], id: \.0) { key, label in
                                        let selected = selectedConf == key
                                        Button(label) {
                                            if selected {
                                                confidenceByIndex.removeValue(forKey: currentIndex)
                                            } else {
                                                confidenceByIndex[currentIndex] = key
                                            }
                                        }
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(selected ? AppTheme.accentSoft : AppTheme.cardSubtle, in: Capsule())
                                    }
                                }
                            }
                        }

                        if hintTier > 0 {
                            Text(String(format: AppLanguage.localized("Hint %d: %@"), hintTier, GrammarGrader.hint(item: item, tier: hintTier)))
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
                                    Text(AppLanguage.localized("Marked as guessed — scheduled earlier for spaced review."))
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.accent)
                                } else if !res.isCorrect && !appealed && currentConf == "certain" {
                                    Text(AppLanguage.localized("High-confidence miss — logged for targeted review."))
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.error)
                                }
                                if !res.isCorrect && !res.isSelfCheck && !appealed {
                                    let submitted = buildSubmittedAnswer(for: item)
                                    Button("Report answer") {
                                        appealed = true
                                        Task {
                                            _ = await SupabaseSyncClient.shared.submitContentFeedback(
                                                installId: settings.installId,
                                                entryId: nil,
                                                headword: item.id,
                                                feedbackType: "grammar_i_was_right",
                                                payload: ["item_id": item.id, "input": submitted]
                                            )
                                        }
                                    }
                                    .font(.caption.weight(.semibold))
                                } else if appealed {
                                    Text("Reported for review. Your score is unchanged.")
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.textSecondary)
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
                                let canPayHint2 = hintTier == 0 || coinBalance >= 5
                                Button {
                                    if hintTier == 0 {
                                        hintTier = 1
                                    } else if coinBalance >= 5 {
                                        _ = settings.spendCoins(
                                            amount: 5,
                                            kind: "spend_hint_2",
                                            reason: "Grammar hint tier 2: \(item.id)",
                                            context: modelContext
                                        )
                                        hintTier = 2
                                    }
                                } label: {
                                    Text(
                                        hintTier == 0
                                            ? AppLanguage.localized("Hint (Free)")
                                            : AppLanguage.localized("Hint (5 coins)")
                                    )
                                }
                                .buttonStyle(.adaptiveBordered)
                                .disabled(!canPayHint2)
                            }

                            if lastGrade == nil {
                                Button(item.type == .freeWrite ? AppLanguage.localized("Self-Check") : AppLanguage.localized("Check")) {
                                    let submitted = buildSubmittedAnswer(for: item)
                                    submittedByIndex[currentIndex] = submitted
                                    let res = GrammarGrader.grade(
                                        item: item,
                                        textInput: textAnswer,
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
                            } else {
                                Button(currentIndex + 1 < session.items.count ? AppLanguage.localized("Next") : AppLanguage.localized("Finish")) {
                                    let finalWrong = item.type.isAutoGraded &&
                                        (lastGrade?.isCorrect == false) &&
                                        !appealedIndices.contains(currentIndex)
                                    if finalWrong {
                                        let conf = confidenceByIndex[currentIndex]
                                        let submitted = submittedByIndex[currentIndex] ?? ""
                                        let actualText = (conf?.isEmpty == false) ? "\(submitted) [\(conf!)]" : submitted
                                        modelContext.insert(ErrorEventRecord(
                                            category: "grammar:\(session.testScope):\(item.targets ?? activeTopicId)",
                                            source: session.testScope,
                                            itemId: item.id,
                                            sessionId: sessionId,
                                            expectedText: lastGrade?.expectedDisplay ?? "",
                                            actualText: actualText
                                        ))
                                        try? modelContext.save()
                                    }
                                    if currentIndex + 1 < session.items.count {
                                        currentIndex += 1
                                        resetItemState(for: session.items[currentIndex])
                                    } else {
                                        finished = true
                                        persistCompletion(session: session)
                                    }
                                }
                                .buttonStyle(.adaptiveBorderedProminent)
                                .frame(maxWidth: .infinity)
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .padding(16)
        }
    }

    @ViewBuilder
    private func itemInputView(
        item: GrammarItem,
        session: LoadedGrammarSession,
        activeTopicId: String,
        activeKeyPointsMd: String
    ) -> some View {
        switch item.type {
        case .mcq:
            VStack(spacing: 8) {
                ForEach(item.options, id: \.self) { option in
                    Button {
                        if lastGrade == nil { textAnswer = option }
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
                    Button(textAnswer == val ? "● \(label)" : label) {
                        if lastGrade == nil { textAnswer = val }
                    }
                    .buttonStyle(.adaptiveBordered)
                    .frame(maxWidth: .infinity)
                }
            }

        case .match:
            VStack(alignment: .leading, spacing: 8) {
                Text(AppLanguage.localized("Tap a left item, then tap its matching right item:"))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(item.pairs, id: \.left) { pair in
                            let matched = matchedPairs[pair.left]
                            Button(matched != nil ? "\(pair.left) → \(matched!)" : pair.left) {
                                guard lastGrade == nil else { return }
                                if matched != nil {
                                    matchedPairs.removeValue(forKey: pair.left)
                                } else {
                                    selectedLeft = selectedLeft == pair.left ? nil : pair.left
                                }
                            }
                            .buttonStyle(.adaptiveBordered)
                        }
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(item.pairs.map(\.right).sorted(), id: \.self) { right in
                            let used = matchedPairs.values.contains(right)
                            Button(right) {
                                guard let left = selectedLeft, lastGrade == nil else { return }
                                matchedPairs[left] = right
                                selectedLeft = nil
                            }
                            .buttonStyle(.adaptiveBordered)
                            .disabled(used || selectedLeft == nil || lastGrade != nil)
                        }
                    }
                }
            }

        case .gapFill:
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(item.blanks.indices), id: \.self) { idx in
                    TextField(String(format: AppLanguage.localized("Blank %d"), idx + 1), text: Binding(
                        get: { idx < blankAnswers.count ? blankAnswers[idx] : "" },
                        set: { val in
                            if lastGrade == nil && idx < blankAnswers.count {
                                blankAnswers[idx] = val
                            }
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .focused($focusedBlankIndex, equals: idx)
                    .onChange(of: focusedBlankIndex) { _, newVal in
                        if let newVal { activeBlankIndex = newVal }
                    }
                }
                apostropheChips { ch in
                    if lastGrade == nil && !blankAnswers.isEmpty {
                        let targetIdx = min(max(0, focusedBlankIndex ?? activeBlankIndex), blankAnswers.count - 1)
                        blankAnswers[targetIdx] += ch
                    }
                }
            }

        case .transform, .errorCorrection:
            VStack(alignment: .leading, spacing: 8) {
                TextField(AppLanguage.localized("Your corrected sentence"), text: $textAnswer)
                    .textFieldStyle(.roundedBorder)
                    .disabled(lastGrade != nil)
                apostropheChips { ch in
                    if lastGrade == nil { textAnswer += ch }
                }
            }

        case .orderWords:
            VStack(alignment: .leading, spacing: 8) {
                let built = orderedIndices.map { item.tokens[$0] }.joined(separator: " ")
                Text(built.isEmpty ? AppLanguage.localized("Tap words below in order…") : built)
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 12))

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(item.tokens.enumerated()), id: \.offset) { idx, token in
                            let used = orderedIndices.contains(idx)
                            Button(token) {
                                guard lastGrade == nil else { return }
                                if let pos = orderedIndices.firstIndex(of: idx) {
                                    orderedIndices.remove(at: pos)
                                } else {
                                    orderedIndices.append(idx)
                                }
                                textAnswer = orderedIndices.map { item.tokens[$0] }.joined(separator: " ")
                            }
                            .buttonStyle(.adaptiveBordered)
                            .opacity(used ? 0.5 : 1.0)
                        }
                    }
                }
            }

        case .freeWrite:
            VStack(alignment: .leading, spacing: 8) {
                TextEditor(text: $textAnswer)
                    .frame(minHeight: 110)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.border))
                let wordCount = textAnswer.split(whereSeparator: { $0.isWhitespace }).count
                Text(String(format: AppLanguage.localized("%d / %d words · Self-check practice (never awards permanent mastery alone)"), wordCount, item.minWords))
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textSecondary)

                ForEach(Array(item.rubric.enumerated()), id: \.offset) { idx, criterion in
                    Toggle(criterion, isOn: Binding(
                        get: { rubricChecks[idx] == true },
                        set: { rubricChecks[idx] = $0 }
                    ))
                    .font(.caption)
                }

                HStack(spacing: 8) {
                    Button(showModelAnswer ? AppLanguage.localized("Hide Model Answer") : AppLanguage.localized("Show Model Answer")) {
                        showModelAnswer.toggle()
                    }
                    .buttonStyle(.adaptiveBordered)

                    Button {
                        coachLoading = true
                        let owner = sessionId
                        let request = loadRequest
                        let itemIndex = currentIndex
                        Task {
                            let res = await SupabaseSyncClient.shared.askAiAssistant(
                                action: "grammar_write_coach",
                                headword: session.title,
                                targetLang: "en",
                                baseLang: settings.appLanguage.rawValue,
                                pos: nil,
                                translations: [],
                                example: item.prompt,
                                learnerLevel: session.levelId,
                                learnerGoal: "grammar",
                                userInput: textAnswer,
                                grammarTopicId: activeTopicId,
                                grammarRule: activeKeyPointsMd,
                                rubric: item.rubric,
                                modelAnswer: item.modelAnswers.first
                            )
                            guard !Task.isCancelled, owner == sessionId,
                                  request == loadRequest, itemIndex == currentIndex else { return }
                            coachResponse = res
                            coachLoading = false
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if coachLoading {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "sparkles")
                            }
                            Text(coachLoading ? AppLanguage.localized("Getting coach feedback…") : AppLanguage.localized("Ask AI Writing Coach"))
                        }
                    }
                    .buttonStyle(.adaptiveBordered)
                    .disabled(wordCount < 3 || coachLoading)
                }

                if showModelAnswer, let model = item.modelAnswers.first {
                    Text(model)
                        .font(.caption)
                        .padding(10)
                        .background(AppTheme.accentSoft.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                }

                if let coachResponse {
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
        switch evaluateGrammarExerciseSummary(
            finished: finished,
            isTest: session.isTest,
            testScope: session.testScope,
            passMark: session.passMark,
            items: session.items,
            gradedItems: gradedItems,
            priorConsecutiveFails: session.priorConsecutiveFails
        ) {
        case .notFinished, .invalid:
            ContentUnavailableView {
                Label(AppLanguage.localized("Grammar exercise unavailable"), systemImage: "text.book.closed")
            } description: {
                Text(AppLanguage.localized("This exercise could not be loaded."))
            } actions: {
                Button(AppLanguage.localized("Retry grammar exercise")) { retryLoad = UUID() }
                    .buttonStyle(.adaptiveBordered)
            }

        case let .unscoredManualPractice(manualItems):
            let referenceItems = manualItems.filter {
                !$0.rubric.isEmpty || ($0.modelAnswers.first?.isEmpty == false)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    AppCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(AppLanguage.localized("Practice complete"))
                                .font(.title3.weight(.bold))
                            Text(AppLanguage.localized("Not scored · Review your writing with the rubric and model answer."))
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        .padding(16)
                    }

                    if !referenceItems.isEmpty {
                        AppCard {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(referenceItems) { manualItem in
                                    if !manualItem.rubric.isEmpty {
                                        Text(AppLanguage.localized("Self-check rubric"))
                                            .font(.headline)
                                        ForEach(Array(manualItem.rubric.enumerated()), id: \.offset) { _, criterion in
                                            Text("• \(criterion)")
                                                .font(.subheadline)
                                        }
                                    }
                                    if let model = manualItem.modelAnswers.first, !model.isEmpty {
                                        Text(AppLanguage.localized("Model answer"))
                                            .font(.headline)
                                        Text(model)
                                            .font(.subheadline)
                                    }
                                }
                            }
                            .padding(14)
                        }
                    }

                    summaryActionButtons
                }
                .padding(16)
            }

        case let .scored(scorePct, correctAuto, totalAuto, passThresholdPct, passed, isTest, testScope, showContinueAnyway):
            let uniqueMissed = Array(Set(missedByIndex.values)).sorted()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    AppCard(backgroundColor: (passed ? AppTheme.success : AppTheme.error).opacity(0.10)) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(
                                testScope == "level" && passed
                                    ? AppLanguage.localized("Course Level Completed!")
                                    : (isTest
                                        ? (passed ? String(format: AppLanguage.localized("Test Passed (%d%%)"), scorePct) : String(format: AppLanguage.localized("Review & Try Again (%d%%)"), scorePct))
                                        : String(format: AppLanguage.localized("Practice Complete (%d%%)"), scorePct))
                            )
                            .font(.title3.weight(.bold))
                            Text(String(format: AppLanguage.localized("%d / %d auto-graded items correct · Pass threshold %d%%"), correctAuto, totalAuto, passThresholdPct))
                                .font(.subheadline)
                            if testScope == "level" && passed {
                                Text(String(format: AppLanguage.localized("Internal course milestone completed for %@ (not an official CEFR certification)."), session.levelId))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                        }
                        .padding(16)
                    }

                    if isTest && !passed {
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
                                            remediationTopic = GrammarTopicLaunch(topicId: tId, step: 2)
                                        }
                                        .buttonStyle(.adaptiveBordered)
                                        Button(String(format: AppLanguage.localized("%@ · Notes & P2"), tId)) {
                                            remediationTopic = GrammarTopicLaunch(topicId: tId, step: 3)
                                        }
                                        .buttonStyle(.adaptiveBordered)
                                    }
                                }
                            }
                            .padding(14)
                        }
                    }

                    if showContinueAnyway {
                        AppCard(backgroundColor: AppTheme.accentSoft.opacity(0.35)) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(AppLanguage.localized("Keep moving forward")).font(.headline)
                                Text(AppLanguage.localized("Two tough tries are part of learning. Add this topic to your FSRS review queue and continue ahead without getting stuck."))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                                Button(AppLanguage.localized("Add to FSRS Review & Continue")) {
                                    scheduleTopicForFsrsSupport(session: session)
                                    dismiss()
                                }
                                .buttonStyle(.adaptiveBordered)
                                .frame(maxWidth: .infinity)
                            }
                            .padding(14)
                        }
                    }

                    summaryActionButtons
                }
                .padding(16)
            }
        }
    }

    @ViewBuilder
    private var summaryActionButtons: some View {
        HStack(spacing: 10) {
            Button(AppLanguage.localized("Retake")) {
                shuffleSeed += 1
            }
            .buttonStyle(.adaptiveBordered)
            .frame(maxWidth: .infinity)

            Button(AppLanguage.localized("Done")) { dismiss() }
                .buttonStyle(.adaptiveBorderedProminent)
                .frame(maxWidth: .infinity)
        }
    }

    private func buildSubmittedAnswer(for item: GrammarItem) -> String {
        switch item.type {
        case .gapFill:
            return blankAnswers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: " | ")
        case .match:
            return matchedPairs.keys.sorted().map { "\($0) -> \(matchedPairs[$0] ?? "")" }.joined(separator: "; ")
        default:
            return textAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func resetItemState(for item: GrammarItem?) {
        textAnswer = ""
        blankAnswers = Array(repeating: "", count: item?.blanks.count ?? 0)
        activeBlankIndex = 0
        focusedBlankIndex = nil
        orderedIndices = []
        selectedLeft = nil
        matchedPairs = [:]
        rubricChecks = [:]
        showModelAnswer = false
        coachResponse = nil
        coachLoading = false
        hintTier = 0
        lastGrade = nil
        appealed = false
    }

    private func loadSession(for request: GrammarExerciseLoadRequest) {
        guard !Task.isCancelled, request.supportsEnglish, request == loadRequest else { return }

        func shuffledIfNeeded(_ items: [GrammarItem]) -> [GrammarItem] {
            request.shuffleSeed == 0 ? items : items.shuffled()
        }

        func priorFailStreak(scope: String, id: String) -> Int {
            let desc = FetchDescriptor<GrammarTestAttemptRecord>(
                predicate: #Predicate { $0.scope == scope && $0.targetId == id },
                sortBy: [SortDescriptor(\GrammarTestAttemptRecord.createdAt, order: .reverse)]
            )
            let existing = (try? modelContext.fetch(desc)) ?? []
            var count = 0
            for att in existing {
                if att.passed { break }
                count += 1
            }
            return count
        }

        let loaded: LoadedGrammarSession? = {
            switch scopeType {
            case "practice":
                let parts = targetId.split(separator: "-")
                let topicId = parts.count >= 3 ? parts.prefix(3).joined(separator: "-") : targetId
                guard let topic = try? repository.loadTopic(id: topicId) else { return nil }
                guard let idx = topic.practice.firstIndex(where: { $0.id == targetId }) else { return nil }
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
                    priorConsecutiveFails: priorFailStreak(scope: "topic", id: topic.index.id),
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
                    priorConsecutiveFails: priorFailStreak(scope: "unit", id: unit.index.id),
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
                    priorConsecutiveFails: priorFailStreak(scope: "level", id: targetId),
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

                if targetId == "interleaved" {
                    let now = Date.now
                    let allProgress = (try? modelContext.fetch(FetchDescriptor<GrammarTopicProgressRecord>())) ?? []
                    let dueList = allProgress
                        .filter { ($0.passed || $0.nextReviewAt != nil) && ($0.nextReviewAt ?? .distantFuture) <= now }
                        .sorted { ($0.nextReviewAt ?? .distantPast) < ($1.nextReviewAt ?? .distantPast) }
                        .prefix(3)
                    var topicQueues: [(GrammarTopicDetail, [GrammarItem])] = []
                    var kpMap: [String: String] = [:]
                    for rec in dueList {
                        if let detail = try? repository.loadTopic(id: rec.topicId) {
                            let q = Array(prioritizedItems(topic: detail).prefix(3))
                            if !q.isEmpty {
                                topicQueues.append((detail, q))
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
                        items: interleaved
                    )
                } else {
                    guard let topic = try? repository.loadTopic(id: targetId) else { return nil }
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
                        items: pool
                    )
                }
            default:
                return nil
            }
        }()

        guard !Task.isCancelled, request == loadRequest else { return }
        let available = loaded.flatMap { $0.items.isEmpty ? nil : $0 }
        sessionId = UUID().uuidString
        currentIndex = 0
        gradedItems = [:]
        missedByIndex = [:]
        appealedIndices = []
        confidenceByIndex = [:]
        submittedByIndex = [:]
        finished = false
        resetItemState(for: available?.items.first)
        completedLoad = GrammarExerciseLoadSnapshot(request: request, session: available)
    }

    private func scheduleTopicForFsrsSupport(session: LoadedGrammarSession) {
        let tid = session.targetId
        let descriptor = FetchDescriptor<GrammarTopicProgressRecord>(predicate: #Predicate { $0.topicId == tid })
        let existing = (try? modelContext.fetch(descriptor))?.first
        let record = existing ?? GrammarTopicProgressRecord(topicId: tid, unitId: session.unitId, levelId: session.levelId)
        let tomorrow = Date.now.addingTimeInterval(86_400)
        if let cur = record.nextReviewAt, cur <= Date.now {
            record.nextReviewAt = cur
        } else {
            record.nextReviewAt = tomorrow
        }
        record.updatedAt = .now
        if existing == nil { modelContext.insert(record) }
        try? modelContext.save()
    }

    private func persistCompletion(session: LoadedGrammarSession) {
        let autoIndices = session.items.indices.filter { session.items[$0].type.isAutoGraded }

        if session.testScope == "practice" {
            let tid = session.targetId
            let descriptor = FetchDescriptor<GrammarTopicProgressRecord>(predicate: #Predicate { $0.topicId == tid })
            let existing = (try? modelContext.fetch(descriptor))?.first
            let record = existing ?? GrammarTopicProgressRecord(topicId: tid, unitId: session.unitId, levelId: session.levelId)
            let practiceBit = 1 << (4 + min(3, max(0, session.practiceStageIndex)))
            record.lessonStageMask |= practiceBit
            let isFreeWrite = autoIndices.isEmpty || session.practiceStageIndex == 3
            if !isFreeWrite && !autoIndices.isEmpty {
                let recIndices = autoIndices.filter { session.items[$0].type.isReceptive }
                let prodIndices = autoIndices.filter { !session.items[$0].type.isReceptive }
                let recRatio = recIndices.isEmpty ? 0.5 : Double(recIndices.filter { gradedItems[$0] == true }.count) / Double(recIndices.count)
                let prodRatio = prodIndices.isEmpty ? 0.5 : Double(prodIndices.filter { gradedItems[$0] == true }.count) / Double(prodIndices.count)
                record.receptiveMastery = max(record.receptiveMastery, min(0.75, recRatio * 0.75))
                record.productiveMastery = max(record.productiveMastery, min(0.75, prodRatio * 0.75))
            }
            record.updatedAt = .now
            if existing == nil { modelContext.insert(record) }
            try? modelContext.save()
            settings.logGrammarDailyActivity(xpDelta: isFreeWrite ? 10 : 12, context: modelContext)
            return
        }

        if session.testScope == "unit_review" {
            settings.logGrammarDailyActivity(xpDelta: 15, context: modelContext)
            return
        }

        guard !autoIndices.isEmpty else { return }

        if session.testScope == "fsrs_review" {
            let grouped = Dictionary(grouping: autoIndices) { session.itemTopicIds[$0] ?? session.targetId }
            for (rawTid, indices) in grouped {
                let correctCount = indices.filter { gradedItems[$0] == true }.count
                let ratio = Double(correctCount) / Double(indices.count)
                let guessedCount = indices.filter { gradedItems[$0] == true && confidenceByIndex[$0] == "guessed" }.count
                let anyGuessed = guessedCount > 0 && guessedCount >= correctCount
                let rating: FsrsRating = ratio < 0.65 ? .again : ((ratio < 0.85 || anyGuessed) ? .hard : (ratio >= 0.95 ? .easy : .good))
                let recIndices = indices.filter { session.items[$0].type.isReceptive }
                let prodIndices = indices.filter { !session.items[$0].type.isReceptive }
                let recRatio = recIndices.isEmpty ? 0.5 : Double(recIndices.filter { gradedItems[$0] == true }.count) / Double(recIndices.count)
                let prodRatio = prodIndices.isEmpty ? 0.5 : Double(prodIndices.filter { gradedItems[$0] == true }.count) / Double(prodIndices.count)

                let tid = rawTid
                let descriptor = FetchDescriptor<GrammarTopicProgressRecord>(predicate: #Predicate { $0.topicId == tid })
                let existing = (try? modelContext.fetch(descriptor))?.first
                let record = existing ?? GrammarTopicProgressRecord(topicId: tid, unitId: session.unitId, levelId: session.levelId, passed: true)
                let fsrsState = FsrsState(
                    stabilityDays: record.stabilityDays,
                    difficulty: record.difficulty,
                    reps: record.repetitions,
                    lapses: record.lapses,
                    vocabState: .review
                )
                let elapsed = record.lastReviewedAt.map { max(0.0, Date.now.timeIntervalSince($0) / 86_400.0) } ?? 0.0
                let scheduled = FsrsScheduler.review(current: fsrsState, rating: rating, elapsedDays: elapsed, context: ReviewContext(skill: .production))
                record.receptiveMastery = min(1.0, (record.receptiveMastery + recRatio) * 0.5)
                record.productiveMastery = min(1.0, (record.productiveMastery + prodRatio) * 0.5)
                record.stabilityDays = scheduled.state.stabilityDays
                record.difficulty = scheduled.state.difficulty
                record.repetitions = scheduled.state.reps
                record.lapses = scheduled.state.lapses
                record.lastReviewedAt = .now
                record.nextReviewAt = scheduled.nextReviewAt
                record.updatedAt = .now
                if existing == nil { modelContext.insert(record) }
            }
            try? modelContext.save()
            settings.recordGrammarFsrsSeenItems(session.items.map(\.id))
            settings.logGrammarDailyActivity(xpDelta: 15, context: modelContext)
            return
        }

        let correctCount = autoIndices.filter { gradedItems[$0] == true }.count
        let total = autoIndices.count
        let pct = (correctCount * 100) / total
        let passed = (Double(correctCount) / Double(total)) >= session.passMark

        let recIndices = autoIndices.filter { session.items[$0].type.isReceptive }
        let prodIndices = autoIndices.filter { !session.items[$0].type.isReceptive }
        let recRatio = recIndices.isEmpty ? 0.5 : Double(recIndices.filter { gradedItems[$0] == true }.count) / Double(recIndices.count)
        let prodRatio = prodIndices.isEmpty ? 0.5 : Double(prodIndices.filter { gradedItems[$0] == true }.count) / Double(prodIndices.count)

        guard session.isTest else { return }
        let missedData = try? JSONEncoder().encode(Array(Set(missedByIndex.values)).sorted())
        let missedJson = missedData.flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        modelContext.insert(GrammarTestAttemptRecord(
            scope: session.testScope,
            targetId: session.targetId,
            scorePct: pct,
            correctCount: correctCount,
            totalCount: total,
            passed: passed,
            missedTargetsJson: missedJson
        ))

        if session.testScope == "topic" {
            let tid = session.targetId
            let descriptor = FetchDescriptor<GrammarTopicProgressRecord>(predicate: #Predicate { $0.topicId == tid })
            let existing = (try? modelContext.fetch(descriptor))?.first
            let record = existing ?? GrammarTopicProgressRecord(topicId: tid, unitId: session.unitId, levelId: session.levelId)
            let fsrsState = record.stabilityDays > 0 || record.repetitions > 0
                ? FsrsState(stabilityDays: record.stabilityDays, difficulty: record.difficulty, reps: record.repetitions, lapses: record.lapses, vocabState: record.passed ? .review : .learning)
                : FsrsState()
            let rating: FsrsRating = !passed ? .again : (pct >= 95 ? .easy : .good)
            let elapsed = record.lastReviewedAt.map { max(0.0, Date.now.timeIntervalSince($0) / 86_400.0) } ?? 0.0
            let scheduled = FsrsScheduler.review(current: fsrsState, rating: rating, elapsedDays: elapsed, skill: .production)
            record.bestScorePct = max(record.bestScorePct, pct)
            record.passed = record.passed || passed
            record.receptiveMastery = max(record.receptiveMastery, recRatio)
            record.productiveMastery = max(record.productiveMastery, prodRatio)
            record.stabilityDays = scheduled.state.stabilityDays
            record.difficulty = scheduled.state.difficulty
            record.repetitions = scheduled.state.reps
            record.lapses = scheduled.state.lapses
            record.lastReviewedAt = .now
            if passed || record.passed {
                record.nextReviewAt = max(Date.now.addingTimeInterval(86_400), scheduled.nextReviewAt)
            }
            record.weakTargetsJson = missedJson
            record.updatedAt = .now
            if existing == nil { modelContext.insert(record) }
        }
        try? modelContext.save()
        let xp = passed ? (session.testScope == "level" ? 60 : (session.testScope == "unit" ? 35 : 20)) : 8
        settings.logGrammarDailyActivity(xpDelta: xp, context: modelContext)
    }
}

private struct GrammarTopicLaunch: Identifiable {
    let topicId: String
    let step: Int
    var id: String { "\(topicId):\(step)" }
}
