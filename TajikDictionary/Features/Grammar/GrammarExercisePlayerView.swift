import SwiftData
import SwiftUI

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
    let items: [GrammarItem]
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
    @State private var session: LoadedGrammarSession?
    @State private var currentIndex = 0
    @State private var textAnswer = ""
    @State private var blankAnswers: [String] = []
    @State private var orderedIndices: [Int] = []
    @State private var selectedLeft: String?
    @State private var matchedPairs: [String: String] = [:]
    @State private var rubricChecks: [Int: Bool] = [:]
    @State private var showModelAnswer = false
    @State private var hintTier = 0
    @State private var lastGrade: GrammarGradeResult?
    @State private var appealed = false
    @State private var gradedItems: [Int: Bool] = [:]
    @State private var missedTargets: [String] = []
    @State private var finished = false
    @State private var remediationTopic: GrammarTopicLaunch?

    private var coinBalance: Int {
        coinRecords.filter { $0.status != "reversed" && $0.status != "rejected" }.reduce(0) { $0 + $1.amount }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let session, !session.items.isEmpty {
                    if finished {
                        summaryView(session: session)
                    } else {
                        exerciseView(session: session)
                    }
                } else {
                    ProgressView("Loading exercises…")
                }
            }
            .background(AppTheme.background)
            .navigationTitle(session?.title ?? "Grammar Practice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .task(id: shuffleSeed) {
                loadSession()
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
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Item \(currentIndex + 1) of \(session.items.count)")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Text(item.type.rawValue.replacingOccurrences(of: "_", with: " ").uppercased())
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(AppTheme.accent)
                }
                ProgressView(value: Double(currentIndex + 1), total: Double(session.items.count))

                if !session.instruction.isEmpty {
                    Text(session.instruction)
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }

                if !session.keyPointsMd.isEmpty && currentIndex == 0 {
                    AppCard(backgroundColor: AppTheme.accentSoft.opacity(0.35)) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("FSRS Key Points Refresher").font(.caption.weight(.bold))
                            GrammarMarkdownSectionView(markdown: session.keyPointsMd)
                        }
                        .padding(12)
                    }
                }

                AppCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(item.prompt).font(.headline)
                        if let cue = item.cue, !cue.isEmpty {
                            Text("Cue: \(cue)")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 8))
                        }

                        itemInputView(item: item)

                        if hintTier > 0 {
                            Text("Hint \(hintTier): \(GrammarGrader.hint(item: item, tier: hintTier))")
                                .font(.caption)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 10))
                        }

                        if let res = lastGrade {
                            VStack(alignment: .leading, spacing: 6) {
                                Label(
                                    res.isCorrect ? "Correct!" : "Expected: \(res.expectedDisplay)",
                                    systemImage: res.isCorrect ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
                                )
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(res.isCorrect ? AppTheme.success : AppTheme.error)
                                if let fb = res.feedback, !fb.isEmpty {
                                    Text(fb).font(.caption)
                                }
                                if !res.isCorrect && !res.isSelfCheck && !appealed {
                                    Button("I was right") {
                                        appealed = true
                                        gradedItems[currentIndex] = true
                                        Task {
                                            _ = await SupabaseSyncClient.shared.submitContentFeedback(
                                                installId: settings.installId,
                                                entryId: nil,
                                                headword: item.id,
                                                feedbackType: "grammar_i_was_right",
                                                payload: ["item_id": item.id, "input": textAnswer]
                                            )
                                        }
                                    }
                                    .font(.caption.weight(.semibold))
                                } else if appealed {
                                    Text("Marked as accepted & feedback sent.")
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(
                                (res.isCorrect ? AppTheme.success : AppTheme.error).opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 12)
                            )
                        }

                        HStack(spacing: 10) {
                            if lastGrade == nil && hintTier < 3 {
                                Button(hintTier == 0 ? "Hint (Free)" : (hintTier == 1 && coinBalance >= 5 ? "Hint (5 coins)" : "Reveal")) {
                                    if hintTier == 1 && coinBalance >= 5 {
                                        _ = settings.spendCoins(
                                            amount: 5,
                                            kind: "grammar_hint",
                                            reason: "Grammar hint tier 2: \(item.id)",
                                            context: modelContext
                                        )
                                    }
                                    hintTier = min(3, hintTier + 1)
                                }
                                .buttonStyle(.bordered)
                            }

                            if lastGrade == nil {
                                Button(item.type == .freeWrite ? "Self-Check" : "Check") {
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
                                            missedTargets.append(item.targets ?? session.targetId)
                                        }
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .frame(maxWidth: .infinity)
                            } else {
                                Button(currentIndex + 1 < session.items.count ? "Next" : "Finish") {
                                    if currentIndex + 1 < session.items.count {
                                        currentIndex += 1
                                        resetItemState(for: session.items[currentIndex])
                                    } else {
                                        finished = true
                                        persistCompletion(session: session)
                                    }
                                }
                                .buttonStyle(.borderedProminent)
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
    private func itemInputView(item: GrammarItem) -> some View {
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
                    .buttonStyle(.plain)
                }
            }

        case .trueFalse:
            HStack(spacing: 10) {
                ForEach([("True", "true"), ("False", "false")], id: \.1) { label, val in
                    Button(textAnswer == val ? "● \(label)" : label) {
                        if lastGrade == nil { textAnswer = val }
                    }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                }
            }

        case .match:
            VStack(alignment: .leading, spacing: 8) {
                Text("Tap a left item, then tap its matching right item:")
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
                            .buttonStyle(.bordered)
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
                            .buttonStyle(.bordered)
                            .disabled(used || selectedLeft == nil || lastGrade != nil)
                        }
                    }
                }
            }

        case .gapFill:
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(item.blanks.indices), id: \.self) { idx in
                    TextField("Blank \(idx + 1)", text: Binding(
                        get: { idx < blankAnswers.count ? blankAnswers[idx] : "" },
                        set: { val in
                            if lastGrade == nil && idx < blankAnswers.count {
                                blankAnswers[idx] = val
                            }
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                }
                apostropheChips { ch in
                    if lastGrade == nil && !blankAnswers.isEmpty {
                        blankAnswers[0] += ch
                    }
                }
            }

        case .transform, .errorCorrection:
            VStack(alignment: .leading, spacing: 8) {
                if item.type == .errorCorrection, let err = item.error, !err.isEmpty {
                    Text("Highlighted error: \"\(err)\"")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.error)
                }
                TextField("Your corrected sentence", text: $textAnswer)
                    .textFieldStyle(.roundedBorder)
                    .disabled(lastGrade != nil)
                apostropheChips { ch in
                    if lastGrade == nil { textAnswer += ch }
                }
            }

        case .orderWords:
            VStack(alignment: .leading, spacing: 8) {
                let built = orderedIndices.map { item.tokens[$0] }.joined(separator: " ")
                Text(built.isEmpty ? "Tap words below in order…" : built)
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
                            .buttonStyle(.bordered)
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
                Text("\(wordCount) / \(item.minWords) words · Self-check practice (never awards permanent mastery alone)")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textSecondary)

                ForEach(Array(item.rubric.enumerated()), id: \.offset) { idx, criterion in
                    Toggle(criterion, isOn: Binding(
                        get: { rubricChecks[idx] == true },
                        set: { rubricChecks[idx] = $0 }
                    ))
                    .font(.caption)
                }

                Button(showModelAnswer ? "Hide Model Answer" : "Show Model Answer") {
                    showModelAnswer.toggle()
                }
                .buttonStyle(.bordered)

                if showModelAnswer, let model = item.modelAnswers.first {
                    Text(model)
                        .font(.caption)
                        .padding(10)
                        .background(AppTheme.accentSoft.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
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
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    @ViewBuilder
    private func summaryView(session: LoadedGrammarSession) -> some View {
        let autoIndices = session.items.indices.filter { session.items[$0].type.isAutoGraded }
        let totalAuto = max(1, autoIndices.count)
        let correctAuto = autoIndices.filter { gradedItems[$0] == true }.count
        let pct = (correctAuto * 100) / totalAuto
        let passed = (Double(correctAuto) / Double(totalAuto)) >= session.passMark
        let uniqueMissed = Array(Set(missedTargets)).sorted()

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                AppCard(backgroundColor: (passed ? AppTheme.success : AppTheme.error).opacity(0.10)) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(
                            session.testScope == "level" && passed
                                ? "Course Level Completed!"
                                : (session.isTest ? (passed ? "Test Passed (\(pct)%)" : "Review & Try Again (\(pct)%)") : "Practice Complete (\(pct)%)")
                        )
                        .font(.title3.weight(.bold))
                        Text("\(correctAuto) / \(totalAuto) auto-graded items correct · Pass threshold \(Int(session.passMark * 100))%")
                            .font(.subheadline)
                        if session.testScope == "level" && passed {
                            Text("Internal course milestone completed for \(session.levelId) (not an official CEFR certification).")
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
                            Text("Targeted Remediation").font(.headline)
                            Text("Review Form and Common Mistakes for each missed topic, then retake.")
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                            ForEach(targets, id: \.self) { tId in
                                HStack(spacing: 8) {
                                    Button("\(tId) · Form") {
                                        remediationTopic = GrammarTopicLaunch(topicId: tId, step: 2)
                                    }
                                    .buttonStyle(.bordered)
                                    Button("\(tId) · Notes & P2") {
                                        remediationTopic = GrammarTopicLaunch(topicId: tId, step: 3)
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                        }
                        .padding(14)
                    }
                }

                HStack(spacing: 10) {
                    Button("Retake") {
                        shuffleSeed += 1
                    }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)

                    Button("Done") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(16)
        }
    }

    private func resetItemState(for item: GrammarItem) {
        textAnswer = ""
        blankAnswers = Array(repeating: "", count: item.blanks.count)
        orderedIndices = []
        selectedLeft = nil
        matchedPairs = [:]
        rubricChecks = [:]
        showModelAnswer = false
        hintTier = 0
        lastGrade = nil
        appealed = false
    }

    private func loadSession() {
        currentIndex = 0
        gradedItems = [:]
        missedTargets = []
        finished = false

        func shuffledIfNeeded(_ items: [GrammarItem]) -> [GrammarItem] {
            shuffleSeed == 0 ? items : items.shuffled()
        }

        let loaded: LoadedGrammarSession? = {
            switch scopeType {
            case "practice":
                let parts = targetId.split(separator: "-")
                let topicId = parts.count >= 3 ? parts.prefix(3).joined(separator: "-") : targetId
                guard let topic = try? repository.loadTopic(id: topicId),
                      let ex = topic.practice.first(where: { $0.id == targetId }) ?? topic.practice.first else {
                    return nil
                }
                return LoadedGrammarSession(
                    title: "\(topic.index.title) · \(ex.stage.uppercased())",
                    instruction: ex.instruction,
                    isTest: false,
                    testScope: "practice",
                    targetId: topic.index.id,
                    unitId: topic.index.unitId,
                    levelId: topic.index.level,
                    passMark: 0.75,
                    keyPointsMd: "",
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
                guard let topic = try? repository.loadTopic(id: targetId) else { return nil }
                let pool = (topic.practice.filter { $0.stage != "free" }.flatMap(\.items) + (topic.test?.items ?? []))
                    .shuffled()
                    .prefix(6)
                return LoadedGrammarSession(
                    title: "FSRS Review · \(topic.index.title)",
                    instruction: "Refresh key points and answer rotating practice items.",
                    isTest: false,
                    testScope: "fsrs_review",
                    targetId: topic.index.id,
                    unitId: topic.index.unitId,
                    levelId: topic.index.level,
                    passMark: 0.75,
                    keyPointsMd: topic.sections["Key Points"] ?? "",
                    items: Array(pool)
                )
            default:
                return nil
            }
        }()

        session = loaded
        if let first = loaded?.items.first {
            resetItemState(for: first)
        }
    }

    private func persistCompletion(session: LoadedGrammarSession) {
        let autoIndices = session.items.indices.filter { session.items[$0].type.isAutoGraded }
        guard !autoIndices.isEmpty else { return }
        let correctCount = autoIndices.filter { gradedItems[$0] == true }.count
        let total = autoIndices.count
        let pct = (correctCount * 100) / total
        let passed = (Double(correctCount) / Double(total)) >= session.passMark

        let recIndices = autoIndices.filter { session.items[$0].type.isReceptive }
        let prodIndices = autoIndices.filter { !session.items[$0].type.isReceptive }
        let recRatio = recIndices.isEmpty ? 0.5 : Double(recIndices.filter { gradedItems[$0] == true }.count) / Double(recIndices.count)
        let prodRatio = prodIndices.isEmpty ? 0.5 : Double(prodIndices.filter { gradedItems[$0] == true }.count) / Double(prodIndices.count)

        let tid = session.targetId
        let descriptor = FetchDescriptor<GrammarTopicProgressRecord>(predicate: #Predicate { $0.topicId == tid })
        let existing = (try? modelContext.fetch(descriptor))?.first

        if session.testScope == "fsrs_review" {
            let ratio = Double(correctCount) / Double(total)
            let rating: FsrsRating = ratio < 0.65 ? .again : (ratio < 0.85 ? .hard : (ratio >= 0.95 ? .easy : .good))
            let record = existing ?? GrammarTopicProgressRecord(topicId: tid, unitId: session.unitId, levelId: session.levelId, passed: true)
            let fsrsState = FsrsState(
                stabilityDays: record.stabilityDays,
                difficulty: record.difficulty,
                reps: record.repetitions,
                lapses: record.lapses,
                vocabState: .review
            )
            let elapsed = record.lastReviewedAt.map { max(0.0, Date.now.timeIntervalSince($0) / 86_400.0) } ?? 0.0
            let scheduled = FsrsScheduler.review(current: fsrsState, rating: rating, elapsedDays: elapsed, skill: .production)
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
            try? modelContext.save()
            return
        }

        guard session.isTest else { return }
        let missedData = try? JSONEncoder().encode(Array(Set(missedTargets)))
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
    }
}

private struct GrammarTopicLaunch: Identifiable {
    let topicId: String
    let step: Int
    var id: String { "\(topicId):\(step)" }
}
