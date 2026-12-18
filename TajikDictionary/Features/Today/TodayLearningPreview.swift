#if DEBUG
import Combine
import CryptoKit
import Foundation
import SwiftUI
import UIKit

enum TodayPrivateCommittedFeedback: Hashable {
    case a2RequestV1

    static func admitted(candidateID: String, revision: String) -> Self? {
        guard candidateID == "zt07.en.a2.request.v1",
              revision == "b51feffc2911eb4e9e7eb2d67995bc6f352e380f975687321c04a5f6dc18e476"
        else { return nil }
        return .a2RequestV1
    }

    func note(for committedText: String) -> String? {
        guard committedText.unicodeScalars.allSatisfy({ value in
            let scalar = value.value
            return (0x20...0x7e).contains(scalar) || scalar == 0x09 || scalar == 0x00a0 || scalar == 0x2019
        }) else { return nil }
        let text = committedText.replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\u{00a0}" })
            .joined(separator: " ").lowercased()
        let exact = "i'd like leave early on tuesday because i have a class."
        let anchored = ["a", "an"].contains { article in
            let prefix = "i'd like leave work early on tuesday because i have \(article) "
            guard text.hasPrefix(prefix), text.hasSuffix(".") else { return false }
            let reason = text.dropFirst(prefix.count).dropLast()
            return (1...32).contains(reason.utf8.count) &&
                reason.utf8.allSatisfy { (97...122).contains($0) }
        }
        guard text == exact || anchored else { return nil }
        return "Пас аз “I’d like” калимаи “to”-ро илова кунед: “I’d like to leave”."
    }
}

/// Optional local/test input. References and stories must come from independently
/// verified private preflight, never from the candidate document itself.
struct TodayPreviewCandidateInput {
    let data: Data
    let expected: TodayCandidate.References
    let vettedStories: [GradedStory]

    var candidateID: String { expected.lessonID }
    var revision: String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    struct SelfReview: Hashable {
        let example: String
        let feedbackTg: String
        var committedFeedback: TodayPrivateCommittedFeedback? = nil
    }

    struct DelayedProbe: Hashable {
        let originalContextID: String
        let promptID: String
        let prompt: String
    }

    struct Prompts: Hashable {
        let title, passage, reader, write, supportTg: String
        let selfReview: SelfReview?
        let delayedProbe: DelayedProbe?
    }

    var prompts: Prompts? {
        guard data.count <= 32_768,
              let candidate = try? TodayCandidate.decode(data, expected: expected, stories: vettedStories),
              let story = vettedStories.first(where: { $0.id == candidate.references.storyID }),
              !story.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !story.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Prompts(title: story.title, passage: story.text, reader: candidate.reader,
                       write: candidate.write, supportTg: candidate.supportTg,
                       selfReview: selfReview(candidate: candidate),
                       delayedProbe: delayedProbe(candidate: candidate))
    }

    private func delayedProbe(candidate: TodayCandidate) -> DelayedProbe? {
        guard candidate.probe.delayDays == 7,
              DelayedTransfer.nonblank(candidate.probe.prompt) else {
            return nil
        }
        return DelayedProbe(
            originalContextID: "\(candidate.references.lessonID)#write",
            promptID: "\(candidate.references.lessonID)#probe-d7",
            prompt: candidate.probe.prompt
        )
    }

    // The base candidate validator has checked the authored rubric order. Optional
    // Tajik feedback shape errors cannot invalidate an otherwise valid opening.
    private func selfReview(candidate: TodayCandidate) -> SelfReview? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = json["rubric"] as? [[String: Any]], rows.count == 3,
              rows.allSatisfy({ row in
                  guard let value = row["feedback_tg"] else { return true }
                  guard let text = value as? String else { return false }
                  return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              }),
              let feedback = rows[2]["feedback_tg"] as? String,
              !feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let example = candidate.rubric.last, example.score == 2, example.next == "continue" else { return nil }
        return SelfReview(
            example: example.example, feedbackTg: feedback,
            committedFeedback: .admitted(candidateID: candidateID, revision: revision)
        )
    }
}

/// First-response state for the private Today preview, gated by a durable commit-before-reveal barrier.
struct TodayPrivateFirstResponse {
    static let maxUTF16 = TodayLearningSlot.maxResponseUTF16
    private(set) var first: String?
    private(set) var revealedReview: TodayPreviewCandidateInput.SelfReview?
    private var hasCommittedFirst = false
    private(set) var committedFeedbackTg: String?

    mutating func revealSelfReview(_ authored: TodayPreviewCandidateInput.SelfReview?) {
        guard let first, revealedReview == nil, let authored else { return }
        if hasCommittedFirst { committedFeedbackTg = authored.committedFeedback?.note(for: first) }
        revealedReview = authored
    }

    /// Restores an already-committed durable response while keeping self-review locked until tapped.
    mutating func restoreCommitted(_ committedText: String) {
        let trimmed = committedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard first == nil, !trimmed.isEmpty, committedText.utf16.count <= Self.maxUTF16 else { return }
        first = committedText
        hasCommittedFirst = true
    }

    @discardableResult
    mutating func submit(_ draft: String) -> Bool {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard first == nil, !trimmed.isEmpty, draft.utf16.count <= Self.maxUTF16 else { return false }
        first = draft
        return true
    }

    /// Executes the commit-before-reveal barrier: durable write plus post-write token
    /// liveness recheck must both succeed before unlocking self-review.
    @MainActor
    @discardableResult
    mutating func commitAndUnlock(
        _ draft: String,
        scope: TodayFirstResponseScope,
        store: TodayLearningSlotStore,
        token: ProfileActivationToken?,
        extraAuthorization: (@MainActor () -> Bool)? = nil,
        now: Date = .now
    ) -> TodayFirstAttemptCommitOutcome {
        guard first == nil else {
            return .rejected(.alreadyCommitted)
        }
        let outcome = store.commitFirstAttempt(
            text: draft,
            scope: scope,
            token: token,
            extraAuthorization: extraAuthorization,
            now: now
        )
        if case .committed(let attempt) = outcome {
            first = attempt.text
            hasCommittedFirst = true
        }
        return outcome
    }
}

/// Supplied by a separate trusted editorial review, never inferred from candidate
/// metadata or first-exercise wording approval. No default attestation is shipped.
struct TodayDelayedProbeAttestation {
    let candidateID: String
    let revision: String
    let originalContextID: String
    let promptID: String
    let reviewedPromptSHA256: String
    let reviewEvidenceID: String

    func matches(scope: TodayFirstResponseScope, probe: TodayPreviewCandidateInput.DelayedProbe) -> Bool {
        guard DelayedTransfer.nonblank(reviewEvidenceID), DelayedTransfer.nonblank(probe.prompt),
              DelayedTransfer.nonblank(probe.originalContextID), DelayedTransfer.nonblank(probe.promptID),
              !probe.originalContextID.utf8.elementsEqual(probe.promptID.utf8) else { return false }
        let digest = SHA256.hash(data: Data(probe.prompt.utf8)).map { String(format: "%02x", $0) }.joined()
        return candidateID.utf8.elementsEqual(scope.candidateID.utf8)
            && revision.utf8.elementsEqual(scope.revision.utf8)
            && originalContextID.utf8.elementsEqual(probe.originalContextID.utf8)
            && promptID.utf8.elementsEqual(probe.promptID.utf8)
            && reviewedPromptSHA256.utf8.elementsEqual(digest.utf8)
    }

    func matches(_ transfer: DelayedTransfer) -> Bool {
        matches(scope: transfer.first.scope.firstResponseScope, probe: .init(
            originalContextID: transfer.first.originalContextID,
            promptID: transfer.probe.unseenContextID,
            prompt: transfer.probe.prompt
        ))
    }
}

/// Debug-only state for the seven-day delayed transfer probe, fenced by `TodayLearningSlotStore`.
struct TodayPrivateDelayedTransfer {
    enum SyncOutcome: Equatable {
        case empty
        case scheduled(DelayedTransfer)
        case unvettedUntil(Int64)
        case rejectedIdentity(Int64)
        case unavailable
        case unauthorized
    }

    enum Admission: Equatable {
        case checking
        case original
        case observeDeadline
        case clockAdjusted
        case due(DelayedTransfer.Presentation)
        case complete
        case unavailable
    }

    private(set) var resolution: SyncOutcome?
    private var resolvedScope: DelayedTransfer.Scope?
    private var observedDueScope: DelayedTransfer.Scope?
    private var rejectedIdentity: (scope: DelayedTransfer.Scope, dueAtMs: Int64)?

    var transfer: DelayedTransfer? {
        if case .scheduled(let value) = resolution { return value }
        return nil
    }

    var isCompleted: Bool { transfer?.isCompleted ?? false }

    var dueAtMs: Int64? {
        switch resolution {
        case .scheduled(let transfer): return transfer.isCompleted ? nil : transfer.dueAtMs
        case .unvettedUntil(let deadline), .rejectedIdentity(let deadline): return deadline
        default: return nil
        }
    }

    func admission(
        scope: DelayedTransfer.Scope,
        now: Date,
        authorized: Bool,
        observedInActivation: Bool = false
    ) -> Admission {
        guard authorized else { return .unavailable }
        guard resolution == nil || resolvedScope == scope else { return .unavailable }
        let observed = observedInActivation || observedDueScope == scope
        switch resolution {
        case nil:
            return .checking
        case .empty:
            return observed ? .unavailable : .original
        case .unavailable, .unauthorized:
            return .unavailable
        case .unvettedUntil(let deadline):
            if DelayedTransfer.epochMs(for: now) < deadline { return observed ? .clockAdjusted : .original }
            return observed ? .unavailable : .observeDeadline
        case .rejectedIdentity(let deadline):
            if DelayedTransfer.epochMs(for: now) < deadline { return observed ? .clockAdjusted : .unavailable }
            return observed ? .unavailable : .observeDeadline
        case .scheduled(let transfer):
            guard transfer.first.scope == scope else { return .unavailable }
            if transfer.isCompleted { return .complete }
            let nowMs = DelayedTransfer.epochMs(for: now)
            if nowMs < transfer.dueAtMs { return observed ? .clockAdjusted : .original }
            guard observed else { return .observeDeadline }
            return transfer.presentation(currentScope: scope, nowMs: nowMs).map(Admission.due) ?? .unavailable
        }
    }

    /// Record the first authorized due observation before showing the unseen prompt.
    /// A later clock rollback can neither expose the original nor make submitting early valid.
    @discardableResult
    mutating func observeDeadline(scope: DelayedTransfer.Scope, now: Date, authorized: Bool) -> Bool {
        guard authorized, observedDueScope != scope, resolvedScope == scope, let dueAtMs,
              DelayedTransfer.epochMs(for: now) >= dueAtMs else {
            return false
        }
        observedDueScope = scope
        return true
    }

    mutating func beginCheck() { resolution = nil }
    mutating func makeUnavailable() {
        if case .rejectedIdentity = resolution { return }
        resolution = .unavailable
    }

    @MainActor
    mutating func syncFromStore(
        scope: TodayFirstResponseScope,
        probe: TodayPreviewCandidateInput.DelayedProbe,
        attestation: TodayDelayedProbeAttestation? = nil,
        store: TodayLearningSlotStore,
        token: ProfileActivationToken?,
        extraAuthorization: (@MainActor () -> Bool)? = nil
    ) -> SyncOutcome {
        let transferScope = DelayedTransfer.Scope(scope)
        resolvedScope = transferScope
        let editoriallyVetted = attestation?.matches(scope: scope, probe: probe) == true
        guard editoriallyVetted else {
            // Keep authorized original practice available before its D7 obligation,
            // without creating a schedule or opening any unreviewed transfer prompt.
            let existing = store.loadDelayedTransfer(
                for: transferScope, token: token, extraAuthorization: extraAuthorization
            )
            if existing != .unauthorized, let rejectedIdentity, rejectedIdentity.scope == transferScope {
                resolution = .rejectedIdentity(rejectedIdentity.dueAtMs)
                return .rejectedIdentity(rejectedIdentity.dueAtMs)
            }
            switch existing {
            case .unauthorized: resolution = .unauthorized
            case .corrupt: resolution = .unavailable
            case .empty, .scheduled:
                switch store.loadFirstAttempt(for: scope, token: token, extraAuthorization: extraAuthorization) {
                case .unauthorized: resolution = .unauthorized
                case .corrupt: resolution = .unavailable
                case .empty: resolution = existing == .empty ? .empty : .unavailable
                case .committed(let first):
                    let start = DelayedTransfer.epochMs(for: first.submittedAt)
                    let (deadline, overflow) = start.addingReportingOverflow(DelayedTransfer.sevenDaysMs)
                    guard !overflow, start > 0 else {
                        resolution = .unavailable
                        return .unavailable
                    }
                    if case .scheduled(let saved) = existing {
                        resolution = saved.isCompleted ? .unavailable : .unvettedUntil(min(deadline, saved.dueAtMs))
                    } else {
                        resolution = .unvettedUntil(deadline)
                    }
                }
            }
            return resolution ?? .unavailable
        }
        let vettedProbe = DelayedTransfer.VettedProbe(
            scope: transferScope,
            unseenContextID: probe.promptID,
            prompt: probe.prompt,
            sameSkillAndUnseenReviewed: editoriallyVetted
        )
        let outcome = store.scheduleDelayedTransferFromSavedFirstAttempt(
            for: scope,
            originalContextID: probe.originalContextID,
            probe: vettedProbe,
            token: token,
            extraAuthorization: extraAuthorization
        )
        let result: SyncOutcome
        switch outcome {
        case .created(let scheduled), .alreadyScheduled(let scheduled):
            if attestation?.matches(scheduled) == true {
                result = .scheduled(scheduled)
            } else {
                return holdRejectedIdentity(scope: transferScope, dueAtMs: scheduled.dueAtMs)
            }
        case .rejected(.noSavedFirstAttempt):
            // An unexpected or unreadable retained schedule is not a clean first visit.
            switch store.loadDelayedTransfer(for: transferScope, token: token, extraAuthorization: extraAuthorization) {
            case .empty: result = .empty
            case .unauthorized: result = .unauthorized
            case .corrupt, .scheduled: result = .unavailable
            }
        case .rejected(.unauthorizedOrStaleToken), .rejected(.postWriteAuthorizationLost):
            result = .unauthorized
        case .rejected:
            // A failed write, in-flight writer, or invalid existing record cannot
            // become permission to show the original exercise.
            result = .unavailable
        }
        resolvedScope = transferScope
        resolution = result
        return result
    }

    @discardableResult
    private mutating func holdRejectedIdentity(scope: DelayedTransfer.Scope, dueAtMs: Int64) -> SyncOutcome {
        let deadline = rejectedIdentity.flatMap { $0.scope == scope ? min($0.dueAtMs, dueAtMs) : nil } ?? dueAtMs
        rejectedIdentity = (scope, deadline)
        resolvedScope = scope
        resolution = .rejectedIdentity(deadline)
        return .rejectedIdentity(deadline)
    }

    /// Serialized with the immediately following store call on the main actor. The
    /// scope is not enough: an earlier writer may have supplied different evidence.
    @MainActor
    private mutating func recheckAttestedTransfer(
        scope: DelayedTransfer.Scope,
        attestation: TodayDelayedProbeAttestation?,
        store: TodayLearningSlotStore,
        token: ProfileActivationToken?,
        extraAuthorization: (@MainActor () -> Bool)?,
        now: Date
    ) -> DelayedTransferCommitFailure? {
        guard let cached = transfer, cached.first.scope == scope,
              let attestation, attestation.matches(cached) else { return .notScheduled }

        func hold(_ state: inout Self, deadline: Int64) {
            state.holdRejectedIdentity(scope: scope, dueAtMs: deadline)
            state.observeDeadline(scope: scope, now: now, authorized: true)
        }

        switch store.loadDelayedTransfer(for: scope, token: token, extraAuthorization: extraAuthorization) {
        case .unauthorized:
            resolution = .unauthorized
            return .unauthorizedOrStaleToken
        case .empty:
            hold(&self, deadline: cached.dueAtMs)
            return .notScheduled
        case .corrupt:
            hold(&self, deadline: cached.dueAtMs)
            return .corruptExistingRecord
        case .scheduled(let actual):
            guard actual.first.scope == scope,
                  actual.first.attemptID.utf8.elementsEqual(cached.first.attemptID.utf8),
                  actual.first.submittedAtMs == cached.first.submittedAtMs,
                  actual.dueAtMs == cached.dueAtMs,
                  attestation.matches(actual) else {
                hold(&self, deadline: min(cached.dueAtMs, actual.dueAtMs))
                return .corruptExistingRecord
            }
            return nil
        }
    }

    func presentation(scope: DelayedTransfer.Scope, now: Date) -> DelayedTransfer.Presentation? {
        transfer?.presentation(currentScope: scope, nowMs: DelayedTransfer.epochMs(for: now))
    }

    @MainActor
    @discardableResult
    mutating func commitUnaided(
        _ draft: String,
        scope: DelayedTransfer.Scope,
        attestation: TodayDelayedProbeAttestation? = nil,
        store: TodayLearningSlotStore,
        token: ProfileActivationToken?,
        extraAuthorization: (@MainActor () -> Bool)? = nil,
        now: Date = .now
    ) -> DelayedTransferCommitOutcome {
        if let failure = recheckAttestedTransfer(scope: scope, attestation: attestation, store: store, token: token,
                                                 extraAuthorization: extraAuthorization, now: now) {
            return .rejected(failure)
        }
        let outcome = store.commitDelayedTransfer(
            response: draft,
            scope: scope,
            wasUnaided: true,
            token: token,
            extraAuthorization: extraAuthorization,
            nowMs: DelayedTransfer.epochMs(for: now)
        )
        if case .committed(let updated) = outcome {
            resolvedScope = scope
            resolution = .scheduled(updated)
        }
        return outcome
    }

    @MainActor
    @discardableResult
    mutating func recordGuidedReplay(
        _ draft: String,
        scope: DelayedTransfer.Scope,
        attestation: TodayDelayedProbeAttestation? = nil,
        store: TodayLearningSlotStore,
        token: ProfileActivationToken?,
        extraAuthorization: (@MainActor () -> Bool)? = nil,
        now: Date = .now
    ) -> DelayedTransferGuidedReplayOutcome {
        if let failure = recheckAttestedTransfer(scope: scope, attestation: attestation, store: store, token: token,
                                                 extraAuthorization: extraAuthorization, now: now) {
            return .rejected(failure)
        }
        let outcome = store.recordDelayedTransferGuidedReplay(
            response: draft,
            scope: scope,
            token: token,
            extraAuthorization: extraAuthorization,
            nowMs: DelayedTransfer.epochMs(for: now)
        )
        if case .recorded(let updated) = outcome {
            resolvedScope = scope
            resolution = .scheduled(updated)
        }
        return outcome
    }
}

/// Reject over-limit edits without truncating the last accepted draft.
struct TodayPrivateDraft {
    private(set) var text = ""
    private(set) var exceededLimit = false

    var canSubmit: Bool {
        !exceededLimit && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    mutating func edit(_ proposed: String) {
        exceededLimit = proposed.utf16.count > TodayPrivateFirstResponse.maxUTF16
        if !exceededLimit { text = proposed }
    }
}

private struct PrivateTodayWritingIdentity: Hashable {
    let profileID: String
    let candidateID: String
    let revision: String
    let prompts: TodayPreviewCandidateInput.Prompts
}

private struct PrivateTodayWritingSection: View {
    let profileID: String
    let candidateID: String
    let revision: String
    let prompts: TodayPreviewCandidateInput.Prompts
    let privateAuthorization: (@MainActor () -> Bool)?
    var onFirstResponseCommitted: () -> Void = {}

    @Environment(SettingsStore.self) private var settings
    @State private var draft = TodayPrivateDraft()
    @State private var response = TodayPrivateFirstResponse()
    @State private var loadFailure = false
    @State private var commitMessage: String?
    @State private var isSubmitting = false

    private var scope: TodayFirstResponseScope {
        TodayFirstResponseScope(profileID: profileID, candidateID: candidateID, revision: revision)
    }

    private var identity: PrivateTodayWritingIdentity {
        PrivateTodayWritingIdentity(profileID: profileID, candidateID: candidateID, revision: revision, prompts: prompts)
    }

    private var isAuthorizedNow: Bool {
        privateAuthorization?() != false
            && !settings.activeProfile.isChild
            && settings.activeProfileId.utf8.elementsEqual(profileID.utf8)
            && settings.isTokenLive(settings.currentActivationToken)
    }

    private var draftBinding: Binding<String> {
        Binding(get: { draft.text }, set: { proposed in
            guard !loadFailure, response.first == nil, isAuthorizedNow else { return }
            let wasRejected = draft.exceededLimit
            draft.edit(proposed)
            if !wasRejected && draft.exceededLimit {
                AccessibilityNotification.Announcement(String(localized:
                    "The writing limit is 2,000 UTF-16 units. Your previous draft was kept."
                )).post()
            }
        })
    }

    var body: some View {
        Section("Writing prompt") {
            Text(verbatim: prompts.write)
            Text(verbatim: prompts.supportTg)
            if loadFailure {
                Text(commitMessage ?? "Private preview unavailable.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let first = response.first {
                Text(verbatim: first).textSelection(.enabled)
                Text("Saved on this device · No score or credit").foregroundStyle(.secondary)
                if let review = response.revealedReview {
                    Text("Худсанҷӣ · намуна, на баҳо").font(.headline)
                    let note = isAuthorizedNow ? response.committedFeedbackTg : nil
                    if let note { Text(verbatim: note) }
                    Text(verbatim: review.example)
                    if note == nil {
                        Text("Шарҳ ба ин намуна аст, на ба ҷавоби шумо.").font(.caption)
                        Text(verbatim: review.feedbackTg)
                    }
                    Text("Ҷавоби дигар ҳам метавонад дуруст бошад.").font(.caption)
                } else if let authored = prompts.selfReview {
                    Button("Кушодани намуна барои худсанҷӣ") {
                        guard isAuthorizedNow else { return }
                        response.revealSelfReview(authored)
                    }
                }
            } else {
                TextField("Your first response", text: draftBinding, axis: .vertical)
                    .lineLimit(3...6)
                    .accessibilityHint(Text("Maximum 2,000 UTF-16 units."))
                Text("Maximum 2,000 UTF-16 units.").font(.caption)
                if draft.exceededLimit {
                    Text("The writing limit is 2,000 UTF-16 units. Your previous draft was kept.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                if let commitMessage {
                    Text(verbatim: commitMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Button("Submit first response") {
                    submitFirstResponse()
                }
                .disabled(!draft.canSubmit || isSubmitting)
            }
        }
        .task(id: identity) {
            restoreCommittedResponse()
        }
        .onDisappear {
            draft = TodayPrivateDraft()
            response = TodayPrivateFirstResponse()
            commitMessage = nil
            isSubmitting = false
        }
    }

    @MainActor
    private func restoreCommittedResponse() {
        let token = settings.currentActivationToken
        switch settings.todayLearningSlots.loadFirstAttempt(
            for: scope,
            token: token,
            extraAuthorization: { privateAuthorization?() != false }
        ) {
        case .empty:
            loadFailure = false
            commitMessage = nil
        case .committed(let attempt):
            loadFailure = false
            commitMessage = nil
            response.restoreCommitted(attempt.text)
            draft = TodayPrivateDraft()
        case .corrupt:
            loadFailure = true
            response = TodayPrivateFirstResponse()
            commitMessage = "Private preview unavailable."
        case .unauthorized:
            loadFailure = true
            response = TodayPrivateFirstResponse()
            commitMessage = "Profile changed. Reopen from Today."
        }
    }

    @MainActor
    private func submitFirstResponse() {
        guard !isSubmitting, !loadFailure, isAuthorizedNow, draft.canSubmit else { return }
        let capturedToken = settings.currentActivationToken
        guard settings.isTokenLive(capturedToken) else {
            loadFailure = true
            commitMessage = "Profile changed. Reopen from Today."
            return
        }

        isSubmitting = true
        defer { isSubmitting = false }

        let outcome = response.commitAndUnlock(
            draft.text,
            scope: scope,
            store: settings.todayLearningSlots,
            token: capturedToken,
            extraAuthorization: { privateAuthorization?() != false }
        )
        switch outcome {
        case .committed:
            commitMessage = nil
            draft = TodayPrivateDraft()
            onFirstResponseCommitted()
        case .rejected(.writeFailed), .rejected(.writeCancelled):
            commitMessage = "Could not save your response. Please try again."
        case .rejected(.alreadyCommitted):
            restoreCommittedResponse()
            if response.first != nil { onFirstResponseCommitted() }
        case .rejected(.corruptExistingRecord):
            loadFailure = true
            commitMessage = "Private preview unavailable."
        case .rejected(.unauthorizedOrStaleToken), .rejected(.postWriteAuthorizationLost):
            loadFailure = true
            commitMessage = "Profile changed. Reopen from Today."
        case .rejected(.blankInput), .rejected(.overLimit), .rejected(.duplicateInFlight):
            break
        }
    }
}

private struct PrivateTodayCandidateSections: View {
    let profileID: String
    let candidateID: String
    let revision: String
    let prompts: TodayPreviewCandidateInput.Prompts
    let token: ProfileActivationToken
    let nowProvider: @MainActor () -> Date
    let privateAuthorization: (@MainActor () -> Bool)?
    let delayedProbeAttestation: (@MainActor () -> TodayDelayedProbeAttestation?)?
    let observedDelayedDeadline: (@MainActor () -> Bool)?
    let onDelayedDeadlineObserved: (@MainActor () -> Void)?

    @Environment(SettingsStore.self) private var settings
    @Environment(\.scenePhase) private var scenePhase
    @State private var delayedState = TodayPrivateDelayedTransfer()
    @State private var draft = TodayPrivateDraft()
    @State private var guidedDraft = TodayPrivateDraft()
    @State private var statusMessage: String?
    @State private var isSubmitting = false
    @State private var clockRevision = UUID()

    private struct DeadlineRefresh: Equatable {
        let dueAtMs: Int64?
        let clockRevision: UUID
    }

    private var firstScope: TodayFirstResponseScope {
        TodayFirstResponseScope(profileID: profileID, candidateID: candidateID, revision: revision)
    }

    private var transferScope: DelayedTransfer.Scope { DelayedTransfer.Scope(firstScope) }

    private var isAuthorizedNow: Bool {
        privateAuthorization?() != false
            && !settings.activeProfile.isChild
            && settings.activeProfileId.utf8.elementsEqual(profileID.utf8)
            && settings.isTokenLive(token)
    }

    private func admission(at now: Date) -> TodayPrivateDelayedTransfer.Admission {
        guard isAuthorizedNow else { return .unavailable }
        guard prompts.delayedProbe != nil else { return .original }
        let state = delayedState.admission(
            scope: transferScope,
            now: now,
            authorized: true,
            observedInActivation: observedDelayedDeadline?() == true
        )
        if let transfer = delayedState.transfer, delayedProbeAttestation?()?.matches(transfer) != true {
            switch state {
            case .due, .complete: return .unavailable
            // Keep the deadline timer and rollback latch alive even when proof is withdrawn.
            default: break
            }
        }
        return state
    }

    private var draftBinding: Binding<String> {
        Binding(get: { draft.text }, set: { proposed in
            guard case .due = admission(at: nowProvider()) else { return }
            draft.edit(proposed)
        })
    }

    private var guidedDraftBinding: Binding<String> {
        Binding(get: { guidedDraft.text }, set: { proposed in
            guard admission(at: nowProvider()) == .complete else { return }
            guidedDraft.edit(proposed)
        })
    }

    var body: some View {
        let now = nowProvider()
        let currentAdmission = admission(at: now)
        let nowMs = DelayedTransfer.epochMs(for: now)
        let nextDeadline = delayedState.dueAtMs.flatMap { $0 > nowMs ? $0 : nil }
        let refresh = DeadlineRefresh(
            dueAtMs: nextDeadline,
            clockRevision: clockRevision
        )
        Form {
            switch currentAdmission {
            case .checking, .observeDeadline:
                Section("Delayed transfer") {
                    ProgressView("Checking practice…")
                }
            case .clockAdjusted:
                Section("Delayed transfer") {
                    Text("Check your device time. This practice will be available when it is due.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .unavailable:
                Section("Delayed transfer") {
                    Text(isAuthorizedNow ? (statusMessage ?? "Private preview unavailable.")
                         : "Profile changed. Reopen from Today.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if isAuthorizedNow, prompts.delayedProbe != nil {
                        Button("Retry") { syncDelayedTransfer() }
                    }
                }
            case .original:
                Section("Private text preview · No progress recorded") {
                    Text(verbatim: prompts.reader)
                    Text(verbatim: prompts.title).font(.headline)
                    Text(verbatim: prompts.passage)
                }
                PrivateTodayWritingSection(
                    profileID: profileID,
                    candidateID: candidateID,
                    revision: revision,
                    prompts: prompts,
                    privateAuthorization: { admission(at: nowProvider()) == .original },
                    onFirstResponseCommitted: { syncDelayedTransfer() }
                )
            case .due(let presentation):
                Section("Delayed transfer · Unseen prompt") {
                    // No original answer, target, hint, model, or feedback in this branch.
                    Text(verbatim: presentation.prompt)
                    TextField("Your delayed response", text: draftBinding, axis: .vertical)
                        .lineLimit(3...6)
                    Text("Maximum 2,000 UTF-16 units.").font(.caption)
                    if draft.exceededLimit {
                        Text("The writing limit is 2,000 UTF-16 units. Your previous draft was kept.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    if let statusMessage {
                        Text(verbatim: statusMessage).font(.caption).foregroundStyle(.red)
                    }
                    Button("Submit delayed response") { submitDelayedResponse(now: nowProvider()) }
                        .disabled(!draft.canSubmit || isSubmitting)
                }
            case .complete:
                Section("Delayed transfer · Complete") {
                    if let evidence = delayedState.transfer?.committed(currentScope: transferScope) {
                        Text(verbatim: evidence.originalResponse).textSelection(.enabled)
                    }
                    Text("Saved on this device · Independent delayed transfer complete")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    let guidedReplays = delayedState.transfer?.recordedGuidedReplays(currentScope: transferScope) ?? []
                    if !guidedReplays.isEmpty {
                        Text("Guided replays (not independent evidence): \(guidedReplays.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    TextField("Optional guided replay", text: guidedDraftBinding, axis: .vertical)
                        .lineLimit(2...4)
                    Button("Record guided replay") { submitGuidedReplay(now: nowProvider()) }
                        .disabled(!guidedDraft.canSubmit || isSubmitting)
                }
            }
        }
        .task { syncDelayedTransfer() }
        .task(id: refresh) {
            guard let dueAtMs = refresh.dueAtMs else { return }
            let nowMs = DelayedTransfer.epochMs(for: nowProvider())
            let (remaining, overflow) = dueAtMs.subtractingReportingOverflow(nowMs)
            // Limit a single wait after a pathological clock jump; avoid a spin at an expired deadline.
            let delay = overflow ? DelayedTransfer.sevenDaysMs : max(1, min(remaining, DelayedTransfer.sevenDaysMs))
            do {
                try await Task.sleep(for: .milliseconds(delay))
            } catch { return }
            guard !Task.isCancelled else { return }
            observeCurrentDeadline()
            clockRevision = UUID()
        }
        .onChange(of: currentAdmission, initial: true) { _, admission in
            if admission == .observeDeadline {
                observeCurrentDeadline()
                clockRevision = UUID()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                syncDelayedTransfer()
                clockRevision = UUID()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            observeCurrentDeadline()
            clockRevision = UUID()
        }
        .onDisappear {
            delayedState.beginCheck()
            draft = TodayPrivateDraft()
            guidedDraft = TodayPrivateDraft()
            statusMessage = nil
            isSubmitting = false
        }
    }

    @MainActor
    private func observeCurrentDeadline() {
        if delayedState.observeDeadline(scope: transferScope, now: nowProvider(), authorized: isAuthorizedNow) {
            onDelayedDeadlineObserved?()
        }
    }

    @MainActor
    private func syncDelayedTransfer() {
        guard isAuthorizedNow, let probe = prompts.delayedProbe else { return }
        statusMessage = nil
        delayedState.beginCheck()
        _ = delayedState.syncFromStore(
            scope: firstScope,
            probe: probe,
            attestation: delayedProbeAttestation?(),
            store: settings.todayLearningSlots,
            token: token,
            extraAuthorization: { isAuthorizedNow }
        )
        observeCurrentDeadline()
    }

    @MainActor
    private func submitDelayedResponse(now: Date) {
        guard !isSubmitting, draft.canSubmit, case .due = admission(at: now) else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        switch delayedState.commitUnaided(
            draft.text,
            scope: transferScope,
            attestation: delayedProbeAttestation?(),
            store: settings.todayLearningSlots,
            token: token,
            extraAuthorization: {
                guard isAuthorizedNow, let probe = prompts.delayedProbe else { return false }
                return delayedProbeAttestation?()?.matches(scope: firstScope, probe: probe) == true
            },
            now: now
        ) {
        case .committed:
            draft = TodayPrivateDraft()
            statusMessage = nil
        case .rejected(.writeFailed), .rejected(.writeCancelled):
            statusMessage = "Could not save your response. Please try again."
        case .rejected(.alreadyCommitted):
            syncDelayedTransfer()
        case .rejected(.corruptExistingRecord), .rejected(.notScheduled):
            delayedState.makeUnavailable()
            statusMessage = "Private preview unavailable."
        case .rejected(.unauthorizedOrStaleToken), .rejected(.postWriteAuthorizationLost):
            delayedState.makeUnavailable()
            statusMessage = "Profile changed. Reopen from Today."
        case .rejected(.notYetDue):
            clockRevision = UUID()
        case .rejected(.notUnaided), .rejected(.blankInput), .rejected(.overLimit),
             .rejected(.duplicateInFlight):
            break
        }
    }

    @MainActor
    private func submitGuidedReplay(now: Date) {
        guard !isSubmitting, guidedDraft.canSubmit, admission(at: now) == .complete else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        switch delayedState.recordGuidedReplay(
            guidedDraft.text,
            scope: transferScope,
            attestation: delayedProbeAttestation?(),
            store: settings.todayLearningSlots,
            token: token,
            extraAuthorization: {
                guard isAuthorizedNow, let probe = prompts.delayedProbe else { return false }
                return delayedProbeAttestation?()?.matches(scope: firstScope, probe: probe) == true
            },
            now: now
        ) {
        case .recorded:
            guidedDraft = TodayPrivateDraft()
            statusMessage = nil
        case .rejected(.corruptExistingRecord), .rejected(.notScheduled):
            delayedState.makeUnavailable()
            statusMessage = "Private preview unavailable."
        case .rejected(.unauthorizedOrStaleToken), .rejected(.postWriteAuthorizationLost):
            delayedState.makeUnavailable()
            statusMessage = "Profile changed. Reopen from Today."
        case .rejected:
            statusMessage = "Could not save your response. Please try again."
        }
    }
}

/// Debug-only private preview boundary for vetted inactive A2 reading and writing prompts.
struct TodayLearningPreview: View {
    let profileID: String
    var privateInput: TodayPreviewCandidateInput? = nil
    var privateAuthorization: (@MainActor () -> Bool)? = nil
    var delayedTransferNow: @MainActor () -> Date = { .now }
    var delayedProbeAttestation: (@MainActor () -> TodayDelayedProbeAttestation?)? = nil
    var observedDelayedDeadline: (@MainActor () -> Bool)? = nil
    var onDelayedDeadlineObserved: (@MainActor () -> Void)? = nil
    @Environment(SettingsStore.self) private var settings

    private struct CandidateIdentity: Hashable {
        let profileID: String
        let storeID: UUID
        let generation: Int64
        let candidateID: String
        let revision: String
        let prompts: TodayPreviewCandidateInput.Prompts
    }

    private var active: Bool {
        privateAuthorization?() != false && !settings.activeProfile.isChild
            && settings.activeProfileId.utf8.elementsEqual(profileID.utf8)
            && settings.isTokenLive(settings.currentActivationToken)
    }

    var body: some View {
        Group {
            if !active {
                Form { Text("Profile changed. Reopen from Today.") }
            } else if let input = privateInput, let prompts = input.prompts {
                PrivateTodayCandidateSections(
                    profileID: profileID,
                    candidateID: input.candidateID,
                    revision: input.revision,
                    prompts: prompts,
                    token: settings.currentActivationToken,
                    nowProvider: delayedTransferNow,
                    privateAuthorization: privateAuthorization,
                    delayedProbeAttestation: delayedProbeAttestation,
                    observedDelayedDeadline: observedDelayedDeadline,
                    onDelayedDeadlineObserved: onDelayedDeadlineObserved
                )
                .id(CandidateIdentity(
                    profileID: profileID,
                    storeID: settings.storeInstanceID,
                    generation: settings.profileActivationGeneration,
                    candidateID: input.candidateID,
                    revision: input.revision,
                    prompts: prompts
                ))
            } else {
                Form { Text("Private preview unavailable.") }
            }
        }
        .navigationTitle("Offline preview")
    }
}
#endif
