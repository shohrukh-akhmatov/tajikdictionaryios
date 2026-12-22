import Foundation
import SwiftData
import SwiftUI

struct GrammarTopicLessonView: View {
    let topicId: String
    let repository: GrammarRepository
    var initialStep: Int = 0

    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var progressRecords: [GrammarTopicProgressRecord]

    private typealias LessonLoad = GrammarLessonLoad<GrammarTopicDetail>
    @State private var lessonLoad = LessonLoad()
    @State private var retryGeneration = UUID()
    @State private var stepIndex = 0
    @State private var lookupWord: String?
    @State private var activeSession: GrammarSessionLaunch?

    private struct LoadScope: Equatable {
        let topicID: String
        let retryGeneration: UUID
        let mount: LessonLoad.Mount?
    }

    private var detail: GrammarTopicDetail? {
        guard case .loaded(let detail) = lessonLoad.outcome(for: topicId) else { return nil }
        return detail
    }

    private var steps: [String] {
        [
            AppLanguage.localized("1. Discover"),
            AppLanguage.localized("2. Meaning"),
            AppLanguage.localized("3. Form"),
            AppLanguage.localized("4. Notes & Practice"),
        ]
    }

    private var topicProgress: GrammarTopicProgressRecord? {
        progressRecords.first { $0.topicId == topicId }
    }

    var body: some View {
        if settings.studyMode.supportsEnglishPractice {
            englishLesson
        } else {
            ContentUnavailableView("English grammar only", systemImage: "text.book.closed",
                                   description: Text("Russian grammar lessons are not available yet."))
        }
    }

    private var englishLesson: some View {
        let scope = LoadScope(topicID: topicId, retryGeneration: retryGeneration, mount: lessonLoad.mount)
        return ScrollView {
            if let detail {
                VStack(alignment: .leading, spacing: 14) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(steps.enumerated()), id: \.offset) { idx, title in
                                Button {
                                    selectStep(idx, scope: scope)
                                } label: {
                                    Text(title)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(stepIndex == idx ? AppTheme.accent : AppTheme.card, in: Capsule())
                                        .foregroundStyle(stepIndex == idx ? .white : AppTheme.textPrimary)
                                }
                                .buttonStyle(.adaptivePlain)
                            }
                        }
                    }

                    if !detail.index.canDo.isEmpty || !detail.index.objectives.isEmpty {
                        AppCard(backgroundColor: AppTheme.accentSoft.opacity(0.35)) {
                            VStack(alignment: .leading, spacing: 6) {
                                if !detail.index.canDo.isEmpty {
                                    Text(AppLanguage.localized("Can-Do Goal")).font(.caption.weight(.bold))
                                    Text(detail.index.canDo).font(.subheadline)
                                }
                                if !detail.index.objectives.isEmpty {
                                    Text(AppLanguage.localized("Learning Objectives (Meaning · Form · Use)"))
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(AppTheme.accent)
                                    ForEach(detail.index.objectives, id: \.self) { obj in
                                        Text("• \(obj)").font(.caption)
                                    }
                                }
                            }
                            .padding(14)
                        }
                    }

                    if !detail.index.prerequisites.isEmpty || !detail.index.recycles.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            if !detail.index.prerequisites.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        Text(AppLanguage.localized("Prerequisites:"))
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(AppTheme.textSecondary)
                                        ForEach(detail.index.prerequisites, id: \.self) { preId in
                                            NavigationLink {
                                                GrammarTopicLessonView(topicId: preId, repository: repository)
                                            } label: {
                                                Text(preId)
                                                    .font(.caption2.weight(.semibold))
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 4)
                                                    .background(AppTheme.card, in: Capsule())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                            if !detail.index.recycles.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        Text(AppLanguage.localized("Recycles:"))
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(AppTheme.textSecondary)
                                        ForEach(detail.index.recycles, id: \.self) { recId in
                                            NavigationLink {
                                                GrammarTopicLessonView(topicId: recId, repository: repository)
                                            } label: {
                                                Text(recId)
                                                    .font(.caption2.weight(.semibold))
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 4)
                                                    .background(AppTheme.card, in: Capsule())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    switch stepIndex {
                    case 0:
                        AppCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(AppLanguage.localized("Guided Discovery")).font(.headline)
                                Text(AppLanguage.localized("Tip: Tap any word below for an instant dictionary lookup & save."))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.accent)
                                GrammarMarkdownSectionView(
                                    markdown: detail.sections["Discover"] ?? "",
                                    onWordTap: { lookupWord = $0 }
                                )
                            }
                            .padding(14)
                        }
                    case 1:
                        AppCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(AppLanguage.localized("Meaning & Use")).font(.headline)
                                GrammarMarkdownSectionView(
                                    markdown: detail.sections["Meaning and Use"] ?? "",
                                    onWordTap: { lookupWord = $0 }
                                )
                            }
                            .padding(14)
                        }
                    case 2:
                        AppCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(AppLanguage.localized("Form")).font(.headline)
                                GrammarMarkdownSectionView(
                                    markdown: detail.sections["Form"] ?? "",
                                    onWordTap: { lookupWord = $0 }
                                )
                            }
                            .padding(14)
                        }
                        if let sound = detail.sections["Spelling and Sound"], !sound.isEmpty {
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(AppLanguage.localized("Spelling & Sound")).font(.headline)
                                    IpaChipRowView(markdown: sound)
                                    GrammarMarkdownSectionView(markdown: sound)
                                }
                                .padding(14)
                            }
                        }
                    default:
                        if let notes = detail.sections["Learner Language Notes"], !notes.isEmpty {
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(AppLanguage.localized("Learner Notes (L1 Contrastive)")).font(.headline)
                                    GrammarMarkdownSectionView(
                                        markdown: notes,
                                        appLanguageCode: settings.appLanguage.rawValue,
                                        prioritizeL1Notes: true
                                    )
                                }
                                .padding(14)
                            }
                        }
                        if let mistakes = detail.sections["Common Mistakes"], !mistakes.isEmpty {
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(AppLanguage.localized("Common Mistakes")).font(.headline)
                                    GrammarMarkdownSectionView(markdown: mistakes)
                                }
                                .padding(14)
                            }
                        }
                        if let examples = detail.sections["Examples"], !examples.isEmpty {
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(AppLanguage.localized("Examples")).font(.headline)
                                    GrammarMarkdownSectionView(markdown: examples, onWordTap: { lookupWord = $0 })
                                }
                                .padding(14)
                            }
                        }
                        if let kp = detail.sections["Key Points"], !kp.isEmpty {
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(AppLanguage.localized("Key Points")).font(.headline)
                                    GrammarMarkdownSectionView(markdown: kp)
                                }
                                .padding(14)
                            }
                        }
                        if let rem = detail.sections["Remediation and Review"], !rem.isEmpty {
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(AppLanguage.localized("Remediation & Study Guide")).font(.headline)
                                    GrammarMarkdownSectionView(markdown: rem)
                                }
                                .padding(14)
                            }
                        }
                    }

                    practiceAndMasteryCard(detail: detail)

                    HStack {
                        if stepIndex > 0 {
                            Button(AppLanguage.localized("Previous")) { selectStep(stepIndex - 1, scope: scope) }
                                .buttonStyle(.adaptiveBordered)
                        }
                        Spacer()
                        if stepIndex < steps.count - 1 {
                            Button(AppLanguage.localized("Next Step")) { selectStep(stepIndex + 1, scope: scope) }
                                .buttonStyle(.adaptiveBorderedProminent)
                        } else if let nextPractice = nextUncompletedPractice(detail: detail) {
                            Button(AppLanguage.localized("Continue Practice")) {
                                activeSession = GrammarSessionLaunch(scopeType: "practice", targetId: nextPractice.id)
                            }
                            .buttonStyle(.adaptiveBorderedProminent)
                        } else if detail.test != nil {
                            Button(AppLanguage.localized("Take Mastery Test")) {
                                activeSession = GrammarSessionLaunch(scopeType: "topic_test", targetId: detail.index.id)
                            }
                            .buttonStyle(.adaptiveBorderedProminent)
                        }
                    }
                }
                .padding(16)
            } else if let failedRequest = lessonLoad.failedRequest(for: scope.topicID, mount: scope.mount) {
                VStack(spacing: 12) {
                    Label(AppLanguage.localized("Lesson unavailable"), systemImage: "text.book.closed")
                        .font(.headline)
                    Button(AppLanguage.localized("Retry lesson")) {
                        retryLesson(failedRequest, scope: scope)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    Button(AppLanguage.localized("Back")) {
                        backFromUnavailable(failedRequest, scope: scope)
                    }
                        .buttonStyle(.adaptiveBordered)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                ProgressView(AppLanguage.localized("Loading lesson…"))
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .background(AppTheme.background)
        .navigationTitle(detail?.index.title ?? topicId)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            lessonLoad.activate()
        }
        .onDisappear {
            lessonLoad.revoke(scope.mount)
        }
        .task(id: scope) {
            guard !Task.isCancelled, isCurrentLessonScope(scope),
                  let request = lessonLoad.begin(topicID: scope.topicID, mount: scope.mount) else { return }
            stepIndex = max(0, min(3, initialStep))
            let loaded = (try? repository.loadTopic(id: request.topicID)).flatMap {
                $0.index.id == request.topicID ? $0 : nil
            }
            guard isCurrentLessonScope(scope) else { return }
            if lessonLoad.finish(request, value: loaded, isCancelled: Task.isCancelled), loaded != nil {
                recordStage(step: stepIndex, scope: scope)
            }
        }
        .sheet(item: Binding(
            get: { lookupWord.map { LookupToken(word: $0) } },
            set: { lookupWord = $0?.word }
        )) { token in
            InlineWordLookupSheet(word: token.word)
        }
        .fullScreenCover(item: $activeSession) { launch in
            GrammarExercisePlayerView(
                repository: repository,
                scopeType: launch.scopeType,
                targetId: launch.targetId
            )
        }
    }

    private func nextUncompletedPractice(detail: GrammarTopicDetail) -> GrammarExerciseSet? {
        let mask = topicProgress?.lessonStageMask ?? 0
        return detail.practice.enumerated().first { (mask & (1 << (4 + $0.offset))) == 0 }?.element
            ?? detail.practice.first
    }

    @ViewBuilder
    private func practiceAndMasteryCard(detail: GrammarTopicDetail) -> some View {
        let mask = topicProgress?.lessonStageMask ?? 0
        let totalPractice = detail.practice.count
        let donePractice = (0..<totalPractice).count(where: { (mask & (1 << (4 + $0))) != 0 })
        let stageInfo: [(title: String, subtitle: String)] = [
            (AppLanguage.localized("Recognition"), AppLanguage.localized("Spot the right form")),
            (AppLanguage.localized("Controlled Practice"), AppLanguage.localized("Guided gap-fills & choices")),
            (AppLanguage.localized("Sentence Building"), AppLanguage.localized("Build & fix sentences")),
            (AppLanguage.localized("Free Writing"), AppLanguage.localized("Use the rule in your own words")),
        ]

        AppCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center) {
                    Text(AppLanguage.localized("Practice & Mastery Check"))
                        .font(.headline)
                    Spacer()
                    if totalPractice > 0 {
                        Text("\(donePractice)/\(totalPractice) \(AppLanguage.localized("done"))")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(donePractice == totalPractice ? AppTheme.success : AppTheme.accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background((donePractice == totalPractice ? AppTheme.success : AppTheme.accent).opacity(0.14), in: Capsule())
                    }
                }

                if totalPractice > 0 {
                    ProgressView(value: Double(donePractice), total: Double(max(1, totalPractice)))
                        .tint(donePractice == totalPractice ? AppTheme.success : AppTheme.accent)
                }

                VStack(spacing: 8) {
                    ForEach(Array(detail.practice.enumerated()), id: \.element.id) { idx, ex in
                        let info = stageInfo[safe: idx] ?? (title: "Practice \(idx + 1)", subtitle: "")
                        let done = (mask & (1 << (4 + idx))) != 0
                        let locked = !settings.plusActive && ex.items.contains(where: { $0.type == .freeWrite })
                        Button {
                            activeSession = GrammarSessionLaunch(scopeType: "practice", targetId: ex.id)
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    Circle()
                                        .fill(done ? AppTheme.success.opacity(0.16) : (locked ? AppTheme.cardSubtle : AppTheme.accentSoft))
                                        .frame(width: 34, height: 34)
                                    if done {
                                        Image(systemName: "checkmark")
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(AppTheme.success)
                                    } else if locked {
                                        Image(systemName: "lock.fill")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(AppTheme.textSecondary)
                                    } else {
                                        Text("\(idx + 1)")
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(AppTheme.accent)
                                    }
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(info.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(AppTheme.textPrimary)
                                    let detailLine = info.subtitle.isEmpty
                                        ? String(format: AppLanguage.localized("%d exercises"), ex.items.count)
                                        : "\(ex.items.count) · \(info.subtitle)"
                                    Text(detailLine)
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)
                                        .lineLimit(1)
                                }

                                Spacer()

                                if done {
                                    Text(AppLanguage.localized("Done"))
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(AppTheme.success)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(AppTheme.success.opacity(0.12), in: Capsule())
                                } else {
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.adaptivePlain)
                    }
                }

                if let test = detail.test {
                    Divider()
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Image(systemName: (topicProgress?.passed == true) ? "checkmark.seal.fill" : "trophy.fill")
                                .font(.title3)
                                .foregroundStyle((topicProgress?.passed == true) ? AppTheme.success : AppTheme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(AppLanguage.localized("Topic Mastery Test"))
                                    .font(.subheadline.weight(.bold))
                                let best = topicProgress?.bestScorePct ?? 0
                                let meta = best > 0
                                    ? String(format: AppLanguage.localized("Pass mark: %d%% · Best: %d%%"), Int(test.passMark * 100), best)
                                    : String(format: AppLanguage.localized("Pass mark: %d%%"), Int(test.passMark * 100))
                                Text(meta)
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                            Spacer()
                        }
                        Button {
                            activeSession = GrammarSessionLaunch(scopeType: "topic_test", targetId: detail.index.id)
                        } label: {
                            Label(
                                topicProgress?.passed == true
                                    ? AppLanguage.localized("Retake Mastery Test")
                                    : AppLanguage.localized("Take Mastery Test"),
                                systemImage: "play.fill"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                    }
                }
            }
            .padding(16)
        }
    }

    private func isCurrentLessonScope(_ scope: LoadScope) -> Bool {
        scope.topicID == topicId &&
            scope.retryGeneration == retryGeneration &&
            lessonLoad.isMounted(scope.mount) &&
            settings.studyMode.supportsEnglishPractice
    }

    private func retryLesson(_ failedRequest: LessonLoad.Request, scope: LoadScope) {
        guard isCurrentLessonScope(scope),
              lessonLoad.prepareRetry(for: failedRequest, topicID: scope.topicID, mount: scope.mount) else { return }
        retryGeneration = UUID()
    }

    private func backFromUnavailable(_ failedRequest: LessonLoad.Request, scope: LoadScope) {
        guard isCurrentLessonScope(scope),
              lessonLoad.failedRequest(for: scope.topicID, mount: scope.mount) == failedRequest,
              lessonLoad.revoke(scope.mount) else { return }
        dismiss()
    }

    private func selectStep(_ step: Int, scope: LoadScope) {
        guard isCurrentLessonScope(scope), detail != nil,
              steps.indices.contains(step), step != stepIndex else { return }
        stepIndex = step
        recordStage(step: step, scope: scope)
    }

    private func recordStage(step: Int, scope: LoadScope) {
        guard !Task.isCancelled, isCurrentLessonScope(scope), let detail else { return }
        let tid = detail.index.id
        let descriptor = FetchDescriptor<GrammarTopicProgressRecord>(predicate: #Predicate { $0.topicId == tid })
        let existing = (try? modelContext.fetch(descriptor))?.first
        let record = existing ?? GrammarTopicProgressRecord(
            topicId: tid,
            unitId: detail.index.unitId,
            levelId: detail.index.level
        )
        record.lessonStageMask |= (1 << step)
        record.updatedAt = .now
        if existing == nil { modelContext.insert(record) }
        try? modelContext.save()
    }
}

private struct LookupToken: Identifiable {
    let word: String
    var id: String { word }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
