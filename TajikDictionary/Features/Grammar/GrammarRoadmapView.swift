import SwiftData
import SwiftUI

struct GrammarRoadmapView: View {
    var initialUnitId: String? = nil
    var onOpenPlacement: () -> Void = {}

    @Environment(SettingsStore.self) private var settings
    @Query private var progressRecords: [GrammarTopicProgressRecord]
    @Query(sort: \GrammarTestAttemptRecord.createdAt, order: .reverse) private var testAttempts: [GrammarTestAttemptRecord]

    @State private var repository = GrammarRepository()
    @State private var courseIndex: GrammarCourseIndex?
    @State private var selectedLevel = "A0"
    @State private var expandedUnitId: String?
    @State private var checklistExpandedUnitIds: Set<String> = []
    @State private var activeSession: GrammarSessionLaunch?

    private var progressByTopic: [String: GrammarTopicProgressRecord] {
        Dictionary(progressRecords.map { ($0.topicId, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private var dueRecords: [GrammarTopicProgressRecord] {
        let now = Date.now
        return progressRecords
            .filter { ($0.passed || $0.nextReviewAt != nil) && ($0.nextReviewAt ?? .distantFuture) <= now }
            .sorted { ($0.nextReviewAt ?? .distantPast) < ($1.nextReviewAt ?? .distantPast) }
    }

    private var weakUnitIds: [String] {
        Array(Set(settings.diagnosticWeakGrammarUnitIds)).sorted()
    }

    private var weakUnitSet: Set<String> {
        Set(weakUnitIds)
    }

    private var passedLevelIds: Set<String> {
        Set(testAttempts.filter { $0.scope == "level" && $0.passed }.map(\.targetId))
    }

    var body: some View {
        if settings.studyMode.supportsEnglishPractice {
            englishRoadmap
        } else {
            ContentUnavailableView("English grammar only", systemImage: "text.book.closed",
                                   description: Text("Russian grammar lessons are not available yet."))
        }
    }

    private var englishRoadmap: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let course = courseIndex {
                    if !dueRecords.isEmpty {
                        AppCard(backgroundColor: AppTheme.accentSoft.opacity(0.45)) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(
                                        dueRecords.count == 1
                                            ? String(format: AppLanguage.localized("%d grammar topic due"), 1)
                                            : String(format: AppLanguage.localized("%d grammar topics due"), dueRecords.count)
                                    )
                                    .font(.subheadline.weight(.bold))
                                    Text(AppLanguage.localized("Spaced FSRS review keeps rules active."))
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                Spacer()
                                Button(AppLanguage.localized("Review")) {
                                    let target = dueRecords.count > 1 ? "interleaved" : dueRecords[0].topicId
                                    activeSession = GrammarSessionLaunch(scopeType: "fsrs_review", targetId: target)
                                }
                                .buttonStyle(.adaptiveBorderedProminent)
                            }
                            .padding(14)
                        }
                    }

                    if !weakUnitIds.isEmpty {
                        AppCard(backgroundColor: AppTheme.secondary.opacity(0.10)) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(AppLanguage.localized("Diagnostic Focus Units"))
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(AppTheme.secondary)
                                Text(AppLanguage.localized("Recommended from your placement check. Tap a unit to jump straight to it."))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(weakUnitIds, id: \.self) { uId in
                                            let unitMeta = course.unit(id: uId)
                                            Button {
                                                if let unitMeta {
                                                    selectedLevel = unitMeta.level
                                                }
                                                expandedUnitId = uId
                                            } label: {
                                                Text(unitMeta.map { "\($0.id) · \($0.title)" } ?? uId)
                                                    .font(.caption.weight(.semibold))
                                            }
                                            .buttonStyle(.adaptiveBordered)
                                        }
                                    }
                                }
                            }
                            .padding(14)
                        }
                    }

                    AppCard {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(AppLanguage.localized("Find or change your starting level"))
                                    .font(.subheadline.weight(.semibold))
                                Text(
                                    settings.placementLevel.map {
                                        String(format: AppLanguage.localized("Current placement: %@ · Jump to any level below"), $0.rawValue)
                                    } ?? AppLanguage.localized("Start at A0 or take the placement check anytime.")
                                )
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                            Spacer()
                            Button(AppLanguage.localized("Placement")) { onOpenPlacement() }
                                .buttonStyle(.adaptiveBordered)
                        }
                        .padding(14)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(course.levels) { lvl in
                                Button {
                                    selectedLevel = lvl.id
                                    expandedUnitId = nil
                                } label: {
                                    Text("\(lvl.id) · \(lvl.name)")
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(
                                            selectedLevel == lvl.id ? AppTheme.accent : AppTheme.card,
                                            in: Capsule()
                                        )
                                        .foregroundStyle(selectedLevel == lvl.id ? .white : AppTheme.textPrimary)
                                }
                                .buttonStyle(.adaptivePlain)
                            }
                        }
                    }

                    if let levelSummary = course.levels.first(where: { $0.id == selectedLevel }) ?? course.levels.first {
                        AppCard {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("\(levelSummary.id) (\(levelSummary.cefr)) — \(levelSummary.name)")
                                        .font(.headline)
                                    Spacer()
                                    Text("GSE \(levelSummary.gseRange.0)–\(levelSummary.gseRange.1)")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppTheme.accent)
                                }
                                Text(levelSummary.description)
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                                if passedLevelIds.contains(levelSummary.id) {
                                    Label(AppLanguage.localized("Course Level Completed"), systemImage: "checkmark.seal.fill")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(AppTheme.success)
                                }
                            }
                            .padding(14)
                        }

                        let units = course.units.filter { $0.level == selectedLevel }
                        ForEach(units) { unit in
                            unitCard(unit: unit, isFirst: unit.id == units.first?.id)
                        }

                        AppCard(backgroundColor: AppTheme.secondary.opacity(0.10)) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(String(format: AppLanguage.localized("%@ Level Exit Test"), levelSummary.id))
                                        .font(.subheadline.weight(.bold))
                                    Text(AppLanguage.localized("Score ≥ 75% to mark this course level completed."))
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                Spacer()
                                Button(settings.plusActive ? AppLanguage.localized("Start Test") : "Level Test · Plus") {
                                    activeSession = GrammarSessionLaunch(scopeType: "level_test", targetId: levelSummary.id)
                                }
                                .buttonStyle(.adaptiveBorderedProminent)
                            }
                            .padding(14)
                        }
                    }
                } else {
                    ProgressView(AppLanguage.localized("Loading A0–C2 grammar curriculum…"))
                        .frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .padding(16)
        }
        .background(AppTheme.background)
        .navigationTitle(AppLanguage.localized("Grammar A0–C2"))
        .task {
            if courseIndex == nil {
                courseIndex = try? repository.loadIndex()
                if let initialUnitId, let u = courseIndex?.unit(id: initialUnitId) {
                    selectedLevel = u.level
                    expandedUnitId = u.id
                } else if let p = settings.placementLevel?.rawValue,
                          ["A0", "A1", "A2", "B1", "B2", "C1", "C2"].contains(p) {
                    selectedLevel = p
                }
            }
        }
        .fullScreenCover(item: $activeSession) { launch in
            GrammarExercisePlayerView(
                repository: repository,
                scopeType: launch.scopeType,
                targetId: launch.targetId
            )
        }
    }

    @ViewBuilder
    private func unitCard(unit: GrammarUnitIndex, isFirst: Bool) -> some View {
        let passedCount = unit.topics.filter { progressByTopic[$0.id]?.passed == true }.count
        let ratio = unit.topics.isEmpty ? 0 : Double(passedCount) / Double(unit.topics.count)
        let isExpanded = expandedUnitId == unit.id || (expandedUnitId == nil && isFirst)

        AppCard {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    expandedUnitId = isExpanded ? "__none__" : unit.id
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("\(unit.id) · \(unit.title)")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(AppTheme.textPrimary)
                                if weakUnitSet.contains(unit.id) {
                                    Text(AppLanguage.localized("Focus"))
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(AppTheme.secondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(AppTheme.secondary.opacity(0.14), in: Capsule())
                                }
                            }
                            Text(String(format: AppLanguage.localized("%d topics · ~%d min · %d/%d passed"), unit.topics.count, unit.estimatedMinutes, passedCount, unit.topics.count))
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        Spacer()
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }
                .buttonStyle(.adaptivePlain)

                ProgressView(value: ratio)

                if isExpanded {
                    ForEach(unit.topics) { topic in
                        Divider()
                        let st = progressByTopic[topic.id]
                        NavigationLink {
                            GrammarTopicLessonView(topicId: topic.id, repository: repository)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        if st?.passed == true {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(AppTheme.success)
                                        }
                                        Text(topic.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(AppTheme.textPrimary)
                                    }
                                    if !topic.canDo.isEmpty {
                                        Text(topic.canDo)
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.textSecondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer()
                                Text(badgeLabel(for: topic, status: st))
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 8))
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                    }

                    if let detail = try? repository.loadUnit(id: unit.id), !detail.checklistMd.isEmpty {
                        let showChecklist = checklistExpandedUnitIds.contains(unit.id)
                        Button {
                            if showChecklist {
                                checklistExpandedUnitIds.remove(unit.id)
                            } else {
                                checklistExpandedUnitIds.insert(unit.id)
                            }
                        } label: {
                            HStack {
                                Text(AppLanguage.localized("Unit Can-Do Checklist"))
                                Spacer()
                                Image(systemName: showChecklist ? "chevron.up" : "chevron.down")
                            }
                        }
                        .buttonStyle(.adaptiveBordered)
                        if showChecklist {
                            GrammarMarkdownSectionView(markdown: detail.checklistMd)
                        }
                    }

                    HStack(spacing: 10) {
                        Button(AppLanguage.localized("Unit Review")) {
                            activeSession = GrammarSessionLaunch(scopeType: "unit_review", targetId: unit.id)
                        }
                        .buttonStyle(.adaptiveBordered)
                        .frame(maxWidth: .infinity)

                        Button(settings.plusActive ? AppLanguage.localized("Unit Test (75%)") : "Unit Test · Plus") {
                            activeSession = GrammarSessionLaunch(scopeType: "unit_test", targetId: unit.id)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(14)
        }
    }

    private func badgeLabel(for topic: GrammarTopicIndex, status: GrammarTopicProgressRecord?) -> String {
        guard let status else { return "~\(topic.estimatedMinutes)m" }
        if status.testedOut { return AppLanguage.localized("Tested Out") }
        if (status.passed || status.nextReviewAt != nil), let due = status.nextReviewAt, due <= .now { return AppLanguage.localized("Due") }
        if status.passed { return "\(status.bestScorePct)%" }
        if status.lessonStageMask > 0 { return AppLanguage.localized("In Progress") }
        return "~\(topic.estimatedMinutes)m"
    }
}

struct GrammarSessionLaunch: Identifiable {
    let scopeType: String
    let targetId: String
    var id: String { "\(scopeType):\(targetId)" }
}
