import SwiftData
import SwiftUI

struct GrammarTopicLessonView: View {
    let topicId: String
    let repository: GrammarRepository
    var initialStep: Int = 0

    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var modelContext
    @Query private var progressRecords: [GrammarTopicProgressRecord]

    @State private var detail: GrammarTopicDetail?
    @State private var stepIndex = 0
    @State private var lookupWord: String?
    @State private var activeSession: GrammarSessionLaunch?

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
        ScrollView {
            if let detail {
                VStack(alignment: .leading, spacing: 14) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(steps.enumerated()), id: \.offset) { idx, title in
                                Button {
                                    stepIndex = idx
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

                    AppCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(AppLanguage.localized("Practice & Mastery Check")).font(.headline)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    let stageNames = [
                                        AppLanguage.localized("P1 Recognition"),
                                        AppLanguage.localized("P2 Controlled"),
                                        AppLanguage.localized("P3 Semi-Controlled"),
                                        AppLanguage.localized("P4 Free Write"),
                                    ]
                                    ForEach(Array(detail.practice.enumerated()), id: \.element.id) { idx, ex in
                                        let label = stageNames[safe: idx] ?? "Practice \(idx + 1)"
                                        let done = ((topicProgress?.lessonStageMask ?? 0) & (1 << (4 + idx))) != 0
                                        Button {
                                            activeSession = GrammarSessionLaunch(scopeType: "practice", targetId: ex.id)
                                        } label: {
                                            HStack(spacing: 4) {
                                                if !settings.plusActive && ex.items.contains(where: { $0.type == .freeWrite }) {
                                                    Image(systemName: "lock.fill")
                                                }
                                                if done {
                                                    Image(systemName: "checkmark.circle.fill")
                                                        .foregroundStyle(AppTheme.success)
                                                }
                                                Text("\(label) (\(ex.items.count))")
                                            }
                                        }
                                        .buttonStyle(.adaptiveBordered)
                                    }
                                }
                            }
                            if let test = detail.test {
                                Button(String(format: AppLanguage.localized("Topic Mastery Test (%d%% pass)"), Int(test.passMark * 100))) {
                                    activeSession = GrammarSessionLaunch(scopeType: "topic_test", targetId: detail.index.id)
                                }
                                .buttonStyle(.adaptiveBorderedProminent)
                                .frame(maxWidth: .infinity)
                            }
                        }
                        .padding(14)
                    }

                    HStack {
                        if stepIndex > 0 {
                            Button(AppLanguage.localized("Previous")) { stepIndex -= 1 }
                                .buttonStyle(.adaptiveBordered)
                        }
                        Spacer()
                        if stepIndex < steps.count - 1 {
                            Button(AppLanguage.localized("Next Step")) { stepIndex += 1 }
                                .buttonStyle(.adaptiveBorderedProminent)
                        } else if let firstPractice = detail.practice.first {
                            Button(AppLanguage.localized("Start P1 Practice")) {
                                activeSession = GrammarSessionLaunch(scopeType: "practice", targetId: firstPractice.id)
                            }
                            .buttonStyle(.adaptiveBorderedProminent)
                        }
                    }
                }
                .padding(16)
            } else {
                ProgressView(AppLanguage.localized("Loading lesson…"))
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .background(AppTheme.background)
        .navigationTitle(detail?.index.title ?? topicId)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: topicId) {
            stepIndex = max(0, min(3, initialStep))
            detail = try? repository.loadTopic(id: topicId)
            recordStage(step: stepIndex)
        }
        .onChange(of: stepIndex) { _, newStep in
            recordStage(step: newStep)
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

    private func recordStage(step: Int) {
        guard let detail else { return }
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
