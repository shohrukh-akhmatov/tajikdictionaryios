import SwiftData
import SwiftUI

struct GrammarRoadmapView: View {
    var onOpenPlacement: () -> Void = {}

    @Environment(SettingsStore.self) private var settings
    @Query private var progressRecords: [GrammarTopicProgressRecord]
    @Query(sort: \GrammarTestAttemptRecord.createdAt, order: .reverse) private var testAttempts: [GrammarTestAttemptRecord]

    @State private var repository = GrammarRepository()
    @State private var courseIndex: GrammarCourseIndex?
    @State private var selectedLevel = "A0"
    @State private var expandedUnitId: String?
    @State private var activeSession: GrammarSessionLaunch?

    private var progressByTopic: [String: GrammarTopicProgressRecord] {
        Dictionary(progressRecords.map { ($0.topicId, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private var dueRecords: [GrammarTopicProgressRecord] {
        let now = Date.now
        return progressRecords.filter { $0.passed && ($0.nextReviewAt ?? .distantFuture) <= now }
    }

    private var passedLevelIds: Set<String> {
        Set(testAttempts.filter { $0.scope == "level" && $0.passed }.map(\.targetId))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let course = courseIndex {
                    if !dueRecords.isEmpty {
                        AppCard(backgroundColor: AppTheme.accentSoft.opacity(0.45)) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(dueRecords.count) grammar topic\(dueRecords.count == 1 ? "" : "s") due")
                                        .font(.subheadline.weight(.bold))
                                    Text("Spaced FSRS review keeps rules active.")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                Spacer()
                                Button("Review") {
                                    activeSession = GrammarSessionLaunch(scopeType: "fsrs_review", targetId: dueRecords[0].topicId)
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            .padding(14)
                        }
                    }

                    AppCard {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Find or change your level")
                                    .font(.subheadline.weight(.semibold))
                                Text(settings.placementLevel.map { "Current placement: \($0.rawValue) · Jump anytime" } ?? "Start at A0 or take the placement check.")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                            Spacer()
                            Button("Placement") { onOpenPlacement() }
                                .buttonStyle(.bordered)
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
                                .buttonStyle(.plain)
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
                                    Label("Course Level Completed", systemImage: "checkmark.seal.fill")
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
                                    Text("\(levelSummary.id) Level Exit Test")
                                        .font(.subheadline.weight(.bold))
                                    Text("Score >= 75% to mark this course level completed.")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                Spacer()
                                Button("Start Test") {
                                    activeSession = GrammarSessionLaunch(scopeType: "level_test", targetId: levelSummary.id)
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            .padding(14)
                        }
                    }
                } else {
                    ProgressView("Loading A0–C2 grammar curriculum…")
                        .frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .padding(16)
        }
        .background(AppTheme.background)
        .navigationTitle("Grammar A0–C2")
        .task {
            if courseIndex == nil {
                courseIndex = try? repository.loadIndex()
                if let p = settings.placementLevel?.rawValue,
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
                            Text("\(unit.id) · \(unit.title)")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(AppTheme.textPrimary)
                            Text("\(unit.topics.count) topics · ~\(unit.estimatedMinutes) min · \(passedCount)/\(unit.topics.count) passed")
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        Spacer()
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }
                .buttonStyle(.plain)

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

                    HStack(spacing: 10) {
                        Button("Unit Review") {
                            activeSession = GrammarSessionLaunch(scopeType: "unit_review", targetId: unit.id)
                        }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)

                        Button("Unit Test (75%)") {
                            activeSession = GrammarSessionLaunch(scopeType: "unit_test", targetId: unit.id)
                        }
                        .buttonStyle(.borderedProminent)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(14)
        }
    }

    private func badgeLabel(for topic: GrammarTopicIndex, status: GrammarTopicProgressRecord?) -> String {
        guard let status else { return "~\(topic.estimatedMinutes)m" }
        if status.testedOut { return "Tested Out" }
        if status.passed, let due = status.nextReviewAt, due <= .now { return "Due" }
        if status.passed { return "\(status.bestScorePct)%" }
        if status.lessonStageMask > 0 { return "In Progress" }
        return "~\(topic.estimatedMinutes)m"
    }
}

struct GrammarSessionLaunch: Identifiable {
    let scopeType: String
    let targetId: String
    var id: String { "\(scopeType):\(targetId)" }
}
