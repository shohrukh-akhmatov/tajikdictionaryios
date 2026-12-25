import Foundation
import SwiftData
import SwiftUI

struct GrammarRoadmapIndexRequest: Equatable {
    let initialUnitId: String?
    let mode: DictionaryMode
    let profileActivation: UUID
    let modeActivation: UUID
    let retryID: UUID

    func admits(current: Self, attempt: UUID, currentAttempt: UUID?, cancelled: Bool) -> Bool {
        !cancelled && self == current && attempt == currentAttempt
    }
}

enum GrammarRoadmapIndexPolicy {
    // Bundle absence, decode errors, permission failures, and unusable indexes
    // cannot be repaired by tapping Retry. Only a proven transient file I/O
    // cause is retryable, including Foundation's wrapper of that POSIX cause.
    static func isRetryableRead(_ error: Error) -> Bool {
        let nsError = error as NSError
        let transient = [POSIXErrorCode.EINTR, .EAGAIN, .EBUSY].map { Int($0.rawValue) }
        if nsError.domain == NSPOSIXErrorDomain {
            return transient.contains(nsError.code)
        }
        guard nsError.domain == NSCocoaErrorDomain,
              nsError.code == CocoaError.Code.fileReadUnknown.rawValue,
              let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError,
              underlying.domain == NSPOSIXErrorDomain else { return false }
        return transient.contains(underlying.code)
    }

    static func isUsable(_ course: GrammarCourseIndex) -> Bool {
        func hasUniqueIDs(_ ids: [String]) -> Bool {
            !ids.isEmpty && ids.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                && Set(ids).count == ids.count
        }
        let levelIDs = course.levels.map(\.id)
        let unitIDs = course.units.map(\.id)
        let topicIDs = course.units.flatMap(\.topics).map(\.id)
        return hasUniqueIDs(levelIDs) && hasUniqueIDs(unitIDs) && hasUniqueIDs(topicIDs)
            && Set(course.units.map(\.level)) == Set(levelIDs)
            && course.units.allSatisfy { !$0.topics.isEmpty }
    }
}

enum GrammarRoadmapActionPolicy {
    /// Keep exact current curriculum identities and first-occurrence order.
    /// Old recommendations remain in storage but cannot point at an empty page.
    static func actionableIDs(_ proposed: [String], available: [String]) -> [String] {
        let availableBytes = Set(available.map { Array($0.utf8) })
        var seen = Set<[UInt8]>()
        return proposed.filter { id in
            let bytes = Array(id.utf8)
            return availableBytes.contains(bytes) && seen.insert(bytes).inserted
        }
    }

    /// A delayed Review tap must not index a changed or now empty due list.
    /// Interleaving is safe only when all rendered due rows identify distinct
    /// current topics; otherwise review one known due topic explicitly.
    static func reviewTarget(rendered: [String], current: [String], available: [String]) -> String? {
        guard rendered.map({ Array($0.utf8) }) == current.map({ Array($0.utf8) }) else { return nil }
        let eligible = actionableIDs(current, available: available)
        guard let first = eligible.first else { return nil }
        return eligible.count > 1 && eligible.count == current.count ? "interleaved" : first
    }
}

@MainActor
struct GrammarRoadmapView: View {
    var initialUnitId: String? = nil
    var onOpenPlacement: () -> Void = {}

    @Environment(SettingsStore.self) private var settings
    @Query private var progressRecords: [GrammarTopicProgressRecord]
    @Query(sort: \GrammarTestAttemptRecord.createdAt, order: .reverse) private var testAttempts: [GrammarTestAttemptRecord]

    @State private var repository = GrammarRepository()
    @State private var indexRead: IndexRead = .idle
    @State private var retryID = UUID()
    @State private var loadAttemptID: UUID?
    @State private var selectedLevel = "A0"
    @State private var expandedUnitId: String?
    @State private var checklistExpandedUnitIds: Set<String> = []
    @State private var activeSession: GrammarSessionLaunch?
    @State private var activeSessionRequest: GrammarRoadmapIndexRequest?
    @State private var libraryVisible = false
    @State private var dueActionRefresh = UUID()


    private enum IndexRead {
        case idle
        case loading(GrammarRoadmapIndexRequest)
        case unusable(GrammarRoadmapIndexRequest)
        case failed(GrammarRoadmapIndexRequest)
        case ready(GrammarRoadmapIndexRequest, GrammarCourseIndex)

        var request: GrammarRoadmapIndexRequest? {
            switch self {
            case .idle: return nil
            case .loading(let request), .unusable(let request), .failed(let request), .ready(let request, _):
                return request
            }
        }
    }

    private var loadRequest: GrammarRoadmapIndexRequest {
        GrammarRoadmapIndexRequest(
            initialUnitId: initialUnitId,
            mode: settings.studyMode,
            profileActivation: settings.savedWordActivation,
            modeActivation: settings.practiceSessionID,
            retryID: retryID
        )
    }

    private var currentRead: IndexRead {
        let request = loadRequest
        return indexRead.request == request ? indexRead : .loading(request)
    }

    private var progressByTopic: [String: GrammarTopicProgressRecord] {
        Dictionary(progressRecords.map { ($0.topicId, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private var dueRecords: [GrammarTopicProgressRecord] {
        // A time-only due boundary need not change @Query. Refresh a denied
        // stale tap so the next rendered count and action agree.
        _ = dueActionRefresh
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
        let request = loadRequest
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if case .ready(_, let course) = currentRead {
                    let knownTopicIDs = course.units.flatMap(\.topics).map(\.id)
                    let renderedDueIDs = dueRecords.map(\.topicId)
                    let actionableDueIDs = GrammarRoadmapActionPolicy.actionableIDs(renderedDueIDs, available: knownTopicIDs)
                    let actionableWeakUnitIDs = GrammarRoadmapActionPolicy.actionableIDs(weakUnitIds,
                        available: course.units.map(\.id))
                    if !actionableDueIDs.isEmpty {
                        AppCard(backgroundColor: AppTheme.accentSoft.opacity(0.45)) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(
                                        actionableDueIDs.count == 1
                                            ? String(format: AppLanguage.localized("%d grammar topic due"), 1)
                                            : String(format: AppLanguage.localized("%d grammar topics due"), actionableDueIDs.count)
                                    )
                                    .font(.subheadline.weight(.bold))
                                    Text(AppLanguage.localized("Spaced FSRS review keeps rules active."))
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                Spacer()
                                Button(AppLanguage.localized("Review")) {
                                    guard libraryVisible, activeSession == nil, hasCurrentIndex(for: request) else { return }
                                    guard let target = GrammarRoadmapActionPolicy.reviewTarget(rendered: renderedDueIDs,
                                        current: dueRecords.map(\.topicId), available: knownTopicIDs) else {
                                        dueActionRefresh = UUID()
                                        return
                                    }
                                    activeSessionRequest = request
                                    activeSession = GrammarSessionLaunch(scopeType: "fsrs_review", targetId: target)
                                }
                                .buttonStyle(.adaptiveBorderedProminent)
                            }
                            .padding(14)
                        }
                    }

                    if !actionableWeakUnitIDs.isEmpty {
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
                                        ForEach(actionableWeakUnitIDs, id: \.self) { uId in
                                            if let unitMeta = course.unit(id: uId) {
                                                Button {
                                                    guard libraryVisible, activeSession == nil, hasCurrentIndex(for: request),
                                                          GrammarRoadmapActionPolicy.actionableIDs(weakUnitIds,
                                                              available: course.units.map(\.id)).contains(uId) else { return }
                                                    selectedLevel = unitMeta.level
                                                    expandedUnitId = unitMeta.id
                                                } label: {
                                                    Text("\(unitMeta.id) · \(unitMeta.title)")
                                                        .font(.caption.weight(.semibold))
                                                }
                                                .buttonStyle(.adaptiveBordered)
                                            }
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
                            Button(AppLanguage.localized("Placement")) {
                                    guard hasCurrentIndex(for: request) else { return }
                                    onOpenPlacement()
                                }
                                .buttonStyle(.adaptiveBordered)
                        }
                        .padding(14)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(course.levels) { lvl in
                                Button {
                                    guard hasCurrentIndex(for: request) else { return }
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
                            unitCard(unit: unit, isFirst: unit.id == units.first?.id, request: request)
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
                                Button(AppLanguage.localized("Start Test")) {
                                    guard hasCurrentIndex(for: request), selectedLevel == levelSummary.id else { return }
                                    activeSessionRequest = request
                                    activeSession = GrammarSessionLaunch(scopeType: "level_test", targetId: levelSummary.id)
                                }
                                .buttonStyle(.adaptiveBorderedProminent)
                            }
                            .padding(14)
                        }

                        // One slot after the group of lessons and level exit
                        // action; never inside a unit's tests or controls.
                        if !units.isEmpty {
                            InlineBannerAd(placement: .grammarLibrary, admitted: {
                                libraryVisible && activeSession == nil && hasCurrentIndex(for: request)
                            })
                        }
                    }
                } else if case .unusable = currentRead {
                    indexUnavailable()
                } else if case .failed = currentRead {
                    indexRetry(message: "Could not load the grammar curriculum.", request: request)
                } else {
                    ProgressView(AppLanguage.localized("Loading A0–C2 grammar curriculum…"))
                        .frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .padding(16)
        }
        .background(AppTheme.background)
        .navigationTitle(AppLanguage.localized("Grammar A0–C2"))
        .onAppear { libraryVisible = true }
        .onDisappear { libraryVisible = false }
        .task(id: request) {
            await loadIndex(for: request)
        }
        .onChange(of: request) { _, _ in
            activeSession = nil
            activeSessionRequest = nil
        }
        .fullScreenCover(item: $activeSession) { launch in
            if let activeSessionRequest, hasCurrentIndex(for: activeSessionRequest) {
                GrammarExercisePlayerView(
                    repository: repository,
                    scopeType: launch.scopeType,
                    targetId: launch.targetId
                )
                .environment(\.inlineAdScope, nil)
            }
        }
    }

    private func hasCurrentIndex(for request: GrammarRoadmapIndexRequest) -> Bool {
        if case .ready(let loadedRequest, _) = currentRead { return loadedRequest == request }
        return false
    }

    private func indexUnavailable() -> some View {
        Text(AppLanguage.localized("Grammar curriculum is unavailable."))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 200)
    }

    private func indexRetry(message: String.LocalizationValue, request: GrammarRoadmapIndexRequest) -> some View {
        VStack(spacing: 12) {
            Text(AppLanguage.localized(message))
                .fixedSize(horizontal: false, vertical: true)
            Button(AppLanguage.localized("Retry grammar curriculum")) {
                guard loadRequest == request, case .failed(let failedRequest) = currentRead,
                      failedRequest == request else { return }
                retryID = UUID()
            }
            .buttonStyle(.adaptiveBorderedProminent)
        }
        .frame(maxWidth: .infinity, minHeight: 200)
    }

    private func loadIndex(for request: GrammarRoadmapIndexRequest) async {
        guard !Task.isCancelled, loadRequest == request else { return }
        // Do not retry a completed or terminal same-request read merely on
        // reappearance. The explicit retry button alone creates a fresh request.
        switch currentRead {
        case .ready, .unusable, .failed: return
        case .idle, .loading: break
        }
        let attempt = UUID()
        loadAttemptID = attempt
        indexRead = .loading(request)
        await Task.yield()
        guard isCurrentAttempt(attempt, request: request) else { return }

        // Keep the existing synchronous repository access. A retry must use a
        // fresh repository rather than an index/root cached by an earlier read.
        let attemptRepository = GrammarRepository()
        do {
            let course = try attemptRepository.loadIndex()
            guard isCurrentAttempt(attempt, request: request) else { return }
            guard GrammarRoadmapIndexPolicy.isUsable(course) else {
                indexRead = .unusable(request)
                return
            }
            repository = attemptRepository
            if let initialUnitId = request.initialUnitId, let unit = course.unit(id: initialUnitId) {
                selectedLevel = unit.level
                expandedUnitId = unit.id
            } else {
                let preferred = settings.placementLevel?.rawValue ?? "A0"
                selectedLevel = course.levels.first(where: { $0.id == preferred })?.id
                    ?? course.levels[0].id
                expandedUnitId = nil
            }
            indexRead = .ready(request, course)
        } catch {
            guard isCurrentAttempt(attempt, request: request) else { return }
            indexRead = GrammarRoadmapIndexPolicy.isRetryableRead(error) ? .failed(request) : .unusable(request)
        }
    }

    private func isCurrentAttempt(_ attempt: UUID, request: GrammarRoadmapIndexRequest) -> Bool {
        request.admits(current: loadRequest, attempt: attempt, currentAttempt: loadAttemptID,
                       cancelled: Task.isCancelled)
    }

    @ViewBuilder
    private func unitCard(unit: GrammarUnitIndex, isFirst: Bool, request: GrammarRoadmapIndexRequest) -> some View {
        let progress = progressByTopic
        let passedCount = unit.topics.filter { progress[$0.id]?.passed == true }.count
        let ratio = unit.topics.isEmpty ? 0 : Double(passedCount) / Double(unit.topics.count)
        let isExpanded = expandedUnitId == unit.id || (expandedUnitId == nil && isFirst)

        AppCard {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    guard hasCurrentIndex(for: request), selectedLevel == unit.level else { return }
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
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.adaptivePlain)

                ProgressView(value: ratio)

                if isExpanded {
                    ForEach(unit.topics) { topic in
                        Divider()
                        let st = progress[topic.id]
                        NavigationLink {
                            if hasCurrentIndex(for: request), selectedLevel == unit.level {
                                GrammarTopicLessonView(topicId: topic.id, repository: repository)
                            }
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
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    if let detail = try? repository.loadUnit(id: unit.id), !detail.checklistMd.isEmpty {
                        let showChecklist = checklistExpandedUnitIds.contains(unit.id)
                        Button {
                            guard hasCurrentIndex(for: request), selectedLevel == unit.level else { return }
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
                            guard hasCurrentIndex(for: request), selectedLevel == unit.level else { return }
                            activeSessionRequest = request
                            activeSession = GrammarSessionLaunch(scopeType: "unit_review", targetId: unit.id)
                        }
                        .buttonStyle(.adaptiveBordered)
                        .frame(maxWidth: .infinity)

                        Button(AppLanguage.localized("Unit Test (75%)")) {
                            guard hasCurrentIndex(for: request), selectedLevel == unit.level else { return }
                            activeSessionRequest = request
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
