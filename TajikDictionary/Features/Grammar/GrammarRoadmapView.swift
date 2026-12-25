import Combine
import Foundation
import SwiftData
import SwiftUI
import UIKit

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

    struct TopicIdentity: Equatable {
        let topicID: String
        let unitID: String
        let levelID: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.topicID.utf8.elementsEqual(rhs.topicID.utf8) &&
                lhs.unitID.utf8.elementsEqual(rhs.unitID.utf8) &&
                lhs.levelID.utf8.elementsEqual(rhs.levelID.utf8)
        }
    }

    struct ReviewSnapshot: Equatable {
        let due: [TopicIdentity]
        let actionable: [String]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.due == rhs.due &&
                lhs.actionable.map { Array($0.utf8) } == rhs.actionable.map { Array($0.utf8) }
        }
    }

    /// The downstream writer requires exactly one stored row for the topic.
    /// Count every row (not only due rows), and require exact course identity.
    /// Canonically equivalent duplicate IDs are also treated as ambiguous.
    static func reviewSnapshot(due: [TopicIdentity], allRows: [TopicIdentity],
                               available: [TopicIdentity]) -> ReviewSnapshot {
        let stored = Dictionary(grouping: allRows, by: \.topicID)
        let course = Dictionary(grouping: available, by: \.topicID)
        let dueGroups = Dictionary(grouping: due, by: \.topicID)
        let actionable = due.compactMap { row -> String? in
            guard dueGroups[row.topicID]?.count == 1,
                  let matches = stored[row.topicID], matches.count == 1, matches.first == row,
                  let candidates = course[row.topicID], candidates.count == 1, candidates.first == row else { return nil }
            return row.topicID
        }
        return .init(due: due, actionable: actionable)
    }

    /// A pending, unique presentation may outlive the source view's own
    /// full-screen-cover transition, but no ordinary route retirement can.
    static func admitsReviewReceipt(expectedVisit: UUID, currentVisit: UUID?, visible: Bool,
                                    receiptID: UUID, ownPresentationRetirementID: UUID?,
                                    expectedRevision: UUID, currentRevision: UUID, foreground: Bool) -> Bool {
        guard foreground, expectedRevision == currentRevision else { return false }
        if visible { return currentVisit == expectedVisit }
        return currentVisit == nil && ownPresentationRetirementID == receiptID
    }

    /// A delayed Review tap must not use a changed or now empty due snapshot.
    /// Interleave only a clean set; otherwise choose one exact unambiguous topic.
    static func reviewTarget(rendered: ReviewSnapshot, current: ReviewSnapshot) -> String? {
        guard rendered == current, let first = current.actionable.first else { return nil }
        return current.actionable.count > 1 && current.actionable.count == current.due.count ? "interleaved" : first
    }
}

@MainActor
struct GrammarRoadmapView: View {
    var initialUnitId: String? = nil
    var onOpenPlacement: () -> Void = {}

    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Query private var progressRecords: [GrammarTopicProgressRecord]
    @Environment(\.scenePhase) private var scenePhase
    @State private var evidenceVisit: UUID?
    @State private var earnedRead: EarnedRead?
    @State private var pendingReviewReceipt: ReviewLaunchReceipt?
    @State private var ownPresentationRetirementID: UUID?
    @State private var admittedReviewLaunchID: UUID?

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

    private struct EarnedRequest: Equatable {
        let owner: WordGameLaunchOrigin
        let index: GrammarRoadmapIndexRequest
        let visit: UUID
        let revision: UUID
        let retry: UUID
        let level: Data
        let targets: [GrammarRecordedEvidence.Target]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.owner == rhs.owner && lhs.owner.owner.profileID.utf8.elementsEqual(rhs.owner.owner.profileID.utf8) &&
                lhs.index == rhs.index && lhs.visit == rhs.visit && lhs.revision == rhs.revision &&
                lhs.retry == rhs.retry && lhs.level == rhs.level && lhs.targets == rhs.targets
        }
    }
    private struct EarnedRead {
        let request: EarnedRequest
        let proofs: GrammarRecordedEvidence.Map?
    }

    private struct ReviewLaunchReceipt {
        let id: UUID
        let request: EarnedRequest
        let rendered: GrammarRoadmapActionPolicy.ReviewSnapshot
        let target: Data
    }

    private var isReviewForeground: Bool {
        scenePhase == .active && UIApplication.shared.applicationState == .active
    }

    private func retireEvidenceRoute(allowOwnPresentation: Bool) {
        if allowOwnPresentation, let pending = pendingReviewReceipt, activeSession?.reviewReceiptID == pending.id {
            ownPresentationRetirementID = pending.id
        } else {
            pendingReviewReceipt = nil
            ownPresentationRetirementID = nil
        }
        evidenceVisit = nil
        earnedRead = nil
    }

    private func activateEvidenceRouteIfVisible() {
        if libraryVisible, isReviewForeground, evidenceVisit == nil { evidenceVisit = UUID() }
    }

    private func clearReviewPresentation() {
        pendingReviewReceipt = nil
        ownPresentationRetirementID = nil
        admittedReviewLaunchID = nil
    }

    private func receiptCurrent(_ receipt: ReviewLaunchReceipt, launch: GrammarSessionLaunch) -> Bool {
        guard activeSession?.reviewReceiptID == receipt.id,
              launch.reviewReceiptID == receipt.id, launch.scopeType == "fsrs_review",
              receipt.target == Data(launch.targetId.utf8), activeSessionRequest == receipt.request.index,
              hasCurrentIndex(for: receipt.request.index), reviewOwnerMatches(receipt.request.owner),
              launch.reviewOwner == receipt.request.owner, receipt.request.level == Data(selectedLevel.utf8),
              receipt.request.retry == dueActionRefresh else { return false }
        return GrammarRoadmapActionPolicy.admitsReviewReceipt(expectedVisit: receipt.request.visit,
            currentVisit: evidenceVisit, visible: libraryVisible, receiptID: receipt.id,
            ownPresentationRetirementID: ownPresentationRetirementID,
            expectedRevision: receipt.request.revision, currentRevision: settings.grammarEvidenceRevision,
            foreground: isReviewForeground)
    }

    private func admitReviewPresentation(_ launch: GrammarSessionLaunch) {
        guard let receipt = pendingReviewReceipt, receipt.id == launch.reviewReceiptID else { return }
        // Consume exactly once, before admitting the player. No refresh may
        // replace the immutable due set or turn this into another launch.
        defer { pendingReviewReceipt = nil; ownPresentationRetirementID = nil }
        guard receiptCurrent(receipt, launch: launch), case .ready(_, let course) = currentRead,
              let current = confirmedReviewSnapshot(for: course, owner: receipt.request.owner),
              let target = GrammarRoadmapActionPolicy.reviewTarget(rendered: receipt.rendered, current: current),
              receipt.target == Data(target.utf8), receiptCurrent(receipt, launch: launch) else { return }
        admittedReviewLaunchID = receipt.id
    }

    private var mountedPersonalRowsCurrent: Bool {
        !modelContext.hasChanges && TodayQueryRowsAdmission.allCurrent(progressRecords, context: modelContext)
    }

    private var evidenceRequest: EarnedRequest? {
        guard libraryVisible, scenePhase == .active, UIApplication.shared.applicationState == .active,
              let visit = evidenceVisit, let owner = observedReviewOwner,
              case .ready(let index, let course) = currentRead,
              let available = GrammarRecordedEvidence.courseTargets(course) else { return nil }
        let rows = GrammarRecordedEvidence.scopedRows(progressRecords, available: available)
        // Only touched topics in the selected level and existing schedules
        // anywhere in the course need attempt lookup. Never hydrate history.
        var targets = rows.compactMap { row -> GrammarRecordedEvidence.Target? in
            let visible = row.levelId.utf8.elementsEqual(selectedLevel.utf8)
            return visible || row.nextReviewAt != nil ? .init(.topic, row.topicId) : nil
        }
        // A genuine zero-score test produces no mastery badge. A positive
        // score or real pass is always represented by the actual writer.
        if let level = course.levels.first(where: { $0.id.utf8.elementsEqual(selectedLevel.utf8) }) {
            targets.append(.init(.level, level.id))
        }
        guard targets.count <= GrammarRecordedEvidence.maximumTargets else { return nil }
        return .init(owner: owner, index: index, visit: visit, revision: settings.grammarEvidenceRevision,
                     retry: dueActionRefresh, level: Data(selectedLevel.utf8), targets: targets)
    }

    private func loadEvidence(_ request: EarnedRequest?) async {
        guard let request, evidenceRequest == request else { return }
        let reader = ModelContext(modelContext.container)
        reader.autosaveEnabled = false
        var proofs: GrammarRecordedEvidence.Map = [:]
        do {
            for (index, target) in request.targets.enumerated() {
                if index.isMultiple(of: 8) {
                    await Task.yield()
                    guard !Task.isCancelled, evidenceRequest == request else { return }
                }
                proofs[target] = try GrammarRecordedEvidence.read(target, in: reader)
            }
            guard !Task.isCancelled, evidenceRequest == request else { return }
            earnedRead = .init(request: request, proofs: proofs)
        } catch {
            guard !Task.isCancelled, evidenceRequest == request else { return }
            earnedRead = .init(request: request, proofs: nil)
        }
    }

    private var currentProofs: GrammarRecordedEvidence.Map? {
        guard let request = evidenceRequest, earnedRead?.request == request else { return nil }
        return earnedRead?.proofs
    }

    private var observedReviewOwner: WordGameLaunchOrigin? {
        guard mountedPersonalRowsCurrent, let mountedOrigin,
              let observed = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: mountedOrigin),
              mountedOrigin.profileID.utf8.elementsEqual(observed.owner.profileID.utf8),
              settings.admitsMountedProfileAuthority(observed.owner) else { return nil }
        return observed
    }

    private func reviewOwnerMatches(_ expected: WordGameLaunchOrigin) -> Bool {
        guard let current = observedReviewOwner else { return false }
        return expected == current && expected.owner.profileID.utf8.elementsEqual(current.owner.profileID.utf8)
    }

    private func reviewSnapshot(for course: GrammarCourseIndex, rows: [GrammarTopicProgressRecord],
                                proofs: GrammarRecordedEvidence.Map,
                                now: Date = .now) -> GrammarRoadmapActionPolicy.ReviewSnapshot {
        guard let available = GrammarRecordedEvidence.courseTargets(course) else {
            return .init(due: [], actionable: [])
        }
        let scoped = GrammarRecordedEvidence.scopedRows(rows, available: available)
        return GrammarRoadmapActionPolicy.reviewSnapshot(
            due: GrammarRecordedEvidence.sortedDue(scoped, now: now, evidence: proofs).map(GrammarRecordedEvidence.identity),
            allRows: rows.map(GrammarRecordedEvidence.identity), available: available)
    }

    private func confirmedReviewSnapshot(for course: GrammarCourseIndex, owner: WordGameLaunchOrigin)
        -> GrammarRoadmapActionPolicy.ReviewSnapshot? {
        guard reviewOwnerMatches(owner), let available = GrammarRecordedEvidence.courseTargets(course) else { return nil }
        let reader = ModelContext(modelContext.container)
        reader.autosaveEnabled = false
        do {
            // One explicit tap may do bounded targeted progress reads for the
            // known course, never a full-history attempt load.
            let rows = try GrammarRecordedEvidence.readRows(in: reader, targets: available)
            let now = Date.now
            var proofs: GrammarRecordedEvidence.Map = [:]
            for row in rows where row.nextReviewAt.map({ $0 <= now }) ?? false {
                let target = GrammarRecordedEvidence.Target(.topic, row.topicId)
                proofs[target] = try GrammarRecordedEvidence.read(target, in: reader, includeBest: false)
            }
            guard reviewOwnerMatches(owner) else { return nil }
            return reviewSnapshot(for: course, rows: rows, proofs: proofs, now: now)
        } catch { return nil }
    }

    private var weakUnitIds: [String] {
        Array(Set(settings.diagnosticWeakGrammarUnitIds)).sorted()
    }

    private var weakUnitSet: Set<String> {
        Set(weakUnitIds)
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
        let renderedEvidenceRequest = evidenceRequest
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if case .ready(_, let course) = currentRead {
                    // A time-only due boundary need not change @Query. Recompute
                    // after a denied stale tap without reloading the curriculum.
                    let _ = dueActionRefresh
                    let personalOwner = observedReviewOwner
                    let proofs = currentProofs
                    let renderedReview = proofs.map { reviewSnapshot(for: course, rows: progressRecords, proofs: $0) }
                    let currentProgress = personalOwner.flatMap { _ in
                        GrammarRecordedEvidence.courseTargets(course).map {
                            Dictionary(uniqueKeysWithValues: GrammarRecordedEvidence.scopedRows(progressRecords, available: $0).map { ($0.topicId, $0) })
                        }
                    }
                    let actionableWeakUnitIDs = personalOwner == nil ? [] :
                        GrammarRoadmapActionPolicy.actionableIDs(weakUnitIds, available: course.units.map(\.id))
                    if personalOwner == nil || (earnedRead != nil && earnedRead?.request == renderedEvidenceRequest && proofs == nil) {
                        Text(AppLanguage.localized("Saved data unavailable"))
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                        if personalOwner != nil, renderedEvidenceRequest != nil {
                            Button(AppLanguage.localized("Retry")) { dueActionRefresh = UUID() }
                                .buttonStyle(.adaptiveBordered)
                        }
                    }
                    if let renderedOwner = personalOwner, let renderedEvidenceRequest, let renderedReview, !renderedReview.actionable.isEmpty {
                        let actionableDueIDs = renderedReview.actionable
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
                                    guard libraryVisible, isReviewForeground, activeSession == nil, hasCurrentIndex(for: request),
                                          evidenceRequest == renderedEvidenceRequest, currentProofs != nil,
                                          reviewOwnerMatches(renderedOwner) else { return }
                                    guard let current = confirmedReviewSnapshot(for: course, owner: renderedOwner),
                                          let target = GrammarRoadmapActionPolicy.reviewTarget(rendered: renderedReview, current: current),
                                          evidenceRequest == renderedEvidenceRequest, currentProofs != nil else {
                                        dueActionRefresh = UUID()
                                        return
                                    }
                                    let receipt = ReviewLaunchReceipt(id: UUID(), request: renderedEvidenceRequest,
                                        rendered: renderedReview, target: Data(target.utf8))
                                    clearReviewPresentation()
                                    pendingReviewReceipt = receipt
                                    activeSessionRequest = request
                                    activeSession = GrammarSessionLaunch(scopeType: "fsrs_review", targetId: target,
                                        reviewOwner: renderedOwner, reviewReceiptID: receipt.id)
                                }
                                .buttonStyle(.adaptiveBorderedProminent)
                            }
                            .padding(14)
                        }
                    }

                    if let renderedPersonalOwner = personalOwner, !actionableWeakUnitIDs.isEmpty {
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
                                                          reviewOwnerMatches(renderedPersonalOwner),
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
                                    personalOwner == nil ? AppLanguage.localized("Saved data unavailable") :
                                        (settings.placementLevel.map {
                                            String(format: AppLanguage.localized("Current placement: %@ · Jump to any level below"), $0.rawValue)
                                        } ?? AppLanguage.localized("Start at A0 or take the placement check anytime."))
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
                                if personalOwner != nil, proofs?[.init(.level, levelSummary.id)]?.passed == true {
                                    Label(AppLanguage.localized("Course Level Completed"), systemImage: "checkmark.seal.fill")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(AppTheme.success)
                                }
                            }
                            .padding(14)
                        }

                        let units = course.units.filter { $0.level == selectedLevel }
                        ForEach(units) { unit in
                            unitCard(unit: unit, isFirst: unit.id == units.first?.id, request: request,
                                progress: currentProgress, proofs: proofs)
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
        .onAppear {
            libraryVisible = true
            // A new source appearance cannot revive a pending old tap.
            pendingReviewReceipt = nil
            ownPresentationRetirementID = nil
            if activeSession == nil { admittedReviewLaunchID = nil }
            evidenceVisit = isReviewForeground ? UUID() : nil
            earnedRead = nil
        }
        .onDisappear {
            libraryVisible = false
            retireEvidenceRoute(allowOwnPresentation: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            retireEvidenceRoute(allowOwnPresentation: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            activateEvidenceRouteIfVisible()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { activateEvidenceRouteIfVisible() }
            else { retireEvidenceRoute(allowOwnPresentation: false) }
        }
        .task(id: renderedEvidenceRequest) {
            await loadEvidence(renderedEvidenceRequest)
        }
        .task(id: request) {
            await loadIndex(for: request)
        }
        .onChange(of: request) { _, _ in
            activeSession = nil
            activeSessionRequest = nil
            clearReviewPresentation()
        }
        .fullScreenCover(item: $activeSession, onDismiss: clearReviewPresentation) { launch in
            Group {
                if let activeSessionRequest, hasCurrentIndex(for: activeSessionRequest),
                   launch.reviewOwner.map(reviewOwnerMatches) ?? true,
                   launch.scopeType != "fsrs_review" || (launch.reviewReceiptID != nil && launch.reviewReceiptID == admittedReviewLaunchID) {
                    GrammarExercisePlayerView(
                        repository: repository,
                        scopeType: launch.scopeType,
                        targetId: launch.targetId
                    )
                    .environment(\.inlineAdScope, nil)
                } else if let receipt = pendingReviewReceipt, receipt.id == launch.reviewReceiptID {
                    ProgressView()
                } else {
                    VStack(spacing: 12) {
                        ContentUnavailableView(AppLanguage.localized("Could not load this practice round"),
                            systemImage: "exclamationmark.triangle")
                        Button(AppLanguage.localized("Close")) { activeSession = nil }
                            .buttonStyle(.adaptiveBordered)
                    }
                }
            }
            .task(id: launch.id) {
                if launch.scopeType == "fsrs_review" { admitReviewPresentation(launch) }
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
    private func unitCard(unit: GrammarUnitIndex, isFirst: Bool, request: GrammarRoadmapIndexRequest,
                          progress: [String: GrammarTopicProgressRecord]?, proofs: GrammarRecordedEvidence.Map?) -> some View {
        let personalProgressCurrent = progress != nil
        let passedCount = proofs.map { earned in
            unit.topics.filter { earned[.init(.topic, $0.id)]?.passed == true }.count
        }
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
                                if personalProgressCurrent, weakUnitSet.contains(unit.id) {
                                    Text(AppLanguage.localized("Focus"))
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(AppTheme.secondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(AppTheme.secondary.opacity(0.14), in: Capsule())
                                }
                            }
                            if let passedCount {
                                Text(String(format: AppLanguage.localized("%d topics · ~%d min · %d/%d passed"), unit.topics.count, unit.estimatedMinutes, passedCount, unit.topics.count))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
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

                if let passedCount, !unit.topics.isEmpty {
                    ProgressView(value: Double(passedCount) / Double(unit.topics.count))
                }

                if isExpanded {
                    ForEach(unit.topics) { topic in
                        Divider()
                        let st = progress?[topic.id]
                        let earned = proofs?[.init(.topic, topic.id)]
                        NavigationLink {
                            if hasCurrentIndex(for: request), selectedLevel == unit.level {
                                GrammarTopicLessonView(topicId: topic.id, repository: repository)
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        if earned?.passed == true {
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
                                Text(badgeLabel(for: topic, status: st, earned: earned))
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

    private func badgeLabel(for topic: GrammarTopicIndex, status: GrammarTopicProgressRecord?,
                            earned: GrammarRecordedEvidence.Summary?) -> String {
        guard let status else { return "~\(topic.estimatedMinutes)m" }
        if let earned, GrammarRecordedEvidence.isDue(status, now: .now, earnedPass: earned.passed) {
            return AppLanguage.localized("Due")
        }
        if earned?.passed == true, let score = earned?.bestScorePct { return "\(score)%" }
        if status.lessonStageMask > 0 { return AppLanguage.localized("In Progress") }
        return "~\(topic.estimatedMinutes)m"
    }
}

struct GrammarSessionLaunch: Identifiable {
    let scopeType: String
    let targetId: String
    var reviewOwner: WordGameLaunchOrigin? = nil
    var reviewReceiptID: UUID? = nil
    var id: String { reviewReceiptID?.uuidString ?? "\(scopeType):\(targetId)" }
}
