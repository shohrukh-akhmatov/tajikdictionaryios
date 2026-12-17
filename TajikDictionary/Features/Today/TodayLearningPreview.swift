#if DEBUG
import CryptoKit
import Foundation
import SwiftUI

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
        return SelfReview(example: example.example, feedbackTg: feedback)
    }
}

/// First-response state for the private Today preview, gated by a durable commit-before-reveal barrier.
struct TodayPrivateFirstResponse {
    static let maxUTF16 = TodayLearningSlot.maxResponseUTF16
    private(set) var first: String?
    private(set) var revealedReview: TodayPreviewCandidateInput.SelfReview?

    mutating func revealSelfReview(_ authored: TodayPreviewCandidateInput.SelfReview?) {
        guard first != nil, revealedReview == nil, let authored else { return }
        revealedReview = authored
    }

    /// Restores an already-committed durable response while keeping self-review locked until tapped.
    mutating func restoreCommitted(_ committedText: String) {
        let trimmed = committedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard first == nil, !trimmed.isEmpty, committedText.utf16.count <= Self.maxUTF16 else { return }
        first = committedText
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
        }
        return outcome
    }
}

/// Debug-only state for the seven-day delayed transfer probe, fenced by `TodayLearningSlotStore`.
struct TodayPrivateDelayedTransfer {
    private(set) var transfer: DelayedTransfer?

    var isCompleted: Bool { transfer?.isCompleted ?? false }

    @MainActor
    mutating func syncFromStore(
        scope: TodayFirstResponseScope,
        probe: TodayPreviewCandidateInput.DelayedProbe,
        store: TodayLearningSlotStore,
        token: ProfileActivationToken?,
        extraAuthorization: (@MainActor () -> Bool)? = nil
    ) -> DelayedTransferLoadState {
        let transferScope = DelayedTransfer.Scope(scope)
        let vettedProbe = DelayedTransfer.VettedProbe(
            scope: transferScope,
            unseenContextID: probe.promptID,
            prompt: probe.prompt,
            sameSkillAndUnseenReviewed: true
        )
        let outcome = store.scheduleDelayedTransferFromSavedFirstAttempt(
            for: scope,
            originalContextID: probe.originalContextID,
            probe: vettedProbe,
            token: token,
            extraAuthorization: extraAuthorization
        )
        switch outcome {
        case .created(let scheduled), .alreadyScheduled(let scheduled):
            transfer = scheduled
            return .scheduled(scheduled)
        case .rejected(.noSavedFirstAttempt):
            transfer = nil
            return .empty
        case .rejected(.corruptExistingRecord):
            transfer = nil
            return .corrupt
        case .rejected(.unauthorizedOrStaleToken), .rejected(.postWriteAuthorizationLost):
            transfer = nil
            return .unauthorized
        case .rejected:
            let loaded = store.loadDelayedTransfer(
                for: transferScope,
                token: token,
                extraAuthorization: extraAuthorization
            )
            if case .scheduled(let existing) = loaded {
                transfer = existing
            } else {
                transfer = nil
            }
            return loaded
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
        store: TodayLearningSlotStore,
        token: ProfileActivationToken?,
        extraAuthorization: (@MainActor () -> Bool)? = nil,
        now: Date = .now
    ) -> DelayedTransferCommitOutcome {
        let outcome = store.commitDelayedTransfer(
            response: draft,
            scope: scope,
            wasUnaided: true,
            token: token,
            extraAuthorization: extraAuthorization,
            nowMs: DelayedTransfer.epochMs(for: now)
        )
        if case .committed(let updated) = outcome {
            transfer = updated
        }
        return outcome
    }

    @MainActor
    @discardableResult
    mutating func recordGuidedReplay(
        _ draft: String,
        scope: DelayedTransfer.Scope,
        store: TodayLearningSlotStore,
        token: ProfileActivationToken?,
        extraAuthorization: (@MainActor () -> Bool)? = nil,
        now: Date = .now
    ) -> DelayedTransferGuidedReplayOutcome {
        let outcome = store.recordDelayedTransferGuidedReplay(
            response: draft,
            scope: scope,
            token: token,
            extraAuthorization: extraAuthorization,
            nowMs: DelayedTransfer.epochMs(for: now)
        )
        if case .recorded(let updated) = outcome {
            transfer = updated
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
                    Text(verbatim: review.example)
                    Text("Шарҳ ба ин намуна аст, на ба ҷавоби шумо.").font(.caption)
                    Text(verbatim: review.feedbackTg)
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

private struct PrivateDelayedTransferSection: View {
    let profileID: String
    let candidateID: String
    let revision: String
    let probe: TodayPreviewCandidateInput.DelayedProbe
    let syncVersion: Int
    let nowProvider: @MainActor () -> Date
    let privateAuthorization: (@MainActor () -> Bool)?
    @Binding var isActiveTransferDue: Bool

    @Environment(SettingsStore.self) private var settings
    @State private var delayedState = TodayPrivateDelayedTransfer()
    @State private var draft = TodayPrivateDraft()
    @State private var guidedDraft = TodayPrivateDraft()
    @State private var loadFailure = false
    @State private var statusMessage: String?
    @State private var isSubmitting = false

    private var firstScope: TodayFirstResponseScope {
        TodayFirstResponseScope(profileID: profileID, candidateID: candidateID, revision: revision)
    }

    private var transferScope: DelayedTransfer.Scope {
        DelayedTransfer.Scope(firstScope)
    }

    private var identity: String {
        "\(profileID)|\(candidateID)|\(revision)|\(probe.promptID)|\(syncVersion)"
    }

    private var isAuthorizedNow: Bool {
        privateAuthorization?() != false
            && !settings.activeProfile.isChild
            && settings.activeProfileId.utf8.elementsEqual(profileID.utf8)
            && settings.isTokenLive(settings.currentActivationToken)
    }

    private var draftBinding: Binding<String> {
        Binding(get: { draft.text }, set: { proposed in
            guard !loadFailure, !delayedState.isCompleted, isAuthorizedNow else { return }
            draft.edit(proposed)
        })
    }

    private var guidedDraftBinding: Binding<String> {
        Binding(get: { guidedDraft.text }, set: { proposed in
            guard !loadFailure, delayedState.isCompleted, isAuthorizedNow else { return }
            guidedDraft.edit(proposed)
        })
    }

    var body: some View {
        let now = nowProvider()
        let presentation = delayedState.presentation(scope: transferScope, now: now)
        let evidence = delayedState.transfer?.committed(currentScope: transferScope)
        let guidedReplays = delayedState.transfer?.recordedGuidedReplays(currentScope: transferScope) ?? []

        Group {
            if loadFailure {
                Section("Delayed transfer") {
                    Text(statusMessage ?? "Private preview unavailable.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let presentation {
                Section("Delayed transfer · Unseen prompt") {
                    // Render unseen transfer prompt only: no original answer, target, hint, model, or feedback.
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
                        Text(verbatim: statusMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    Button("Submit delayed response") {
                        submitDelayedResponse(now: nowProvider())
                    }
                    .disabled(!draft.canSubmit || isSubmitting)
                }
            } else if let evidence {
                Section("Delayed transfer · Complete") {
                    Text(verbatim: evidence.originalResponse).textSelection(.enabled)
                    Text("Saved on this device · Independent delayed transfer complete")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !guidedReplays.isEmpty {
                        Text("Guided replays (not independent evidence): \(guidedReplays.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    TextField("Optional guided replay", text: guidedDraftBinding, axis: .vertical)
                        .lineLimit(2...4)
                    Button("Record guided replay") {
                        submitGuidedReplay(now: nowProvider())
                    }
                    .disabled(!guidedDraft.canSubmit || isSubmitting)
                }
            }
        }
        .task(id: identity) {
            syncDelayedTransfer()
        }
        .onDisappear {
            delayedState = TodayPrivateDelayedTransfer()
            draft = TodayPrivateDraft()
            guidedDraft = TodayPrivateDraft()
            statusMessage = nil
            isSubmitting = false
            isActiveTransferDue = false
        }
    }

    @MainActor
    private func syncDelayedTransfer() {
        let token = settings.currentActivationToken
        switch delayedState.syncFromStore(
            scope: firstScope,
            probe: probe,
            store: settings.todayLearningSlots,
            token: token,
            extraAuthorization: { privateAuthorization?() != false }
        ) {
        case .empty:
            loadFailure = false
            statusMessage = nil
            isActiveTransferDue = false
        case .scheduled(let transfer):
            loadFailure = false
            statusMessage = nil
            let nowMs = DelayedTransfer.epochMs(for: nowProvider())
            isActiveTransferDue = transfer.presentation(currentScope: transferScope, nowMs: nowMs) != nil
        case .corrupt:
            loadFailure = true
            statusMessage = "Private preview unavailable."
            isActiveTransferDue = false
        case .unauthorized:
            loadFailure = true
            statusMessage = "Profile changed. Reopen from Today."
            isActiveTransferDue = false
        }
    }

    @MainActor
    private func submitDelayedResponse(now: Date) {
        guard !isSubmitting, !loadFailure, isAuthorizedNow, draft.canSubmit else { return }
        let capturedToken = settings.currentActivationToken
        guard settings.isTokenLive(capturedToken) else {
            loadFailure = true
            statusMessage = "Profile changed. Reopen from Today."
            return
        }
        isSubmitting = true
        defer { isSubmitting = false }

        switch delayedState.commitUnaided(
            draft.text,
            scope: transferScope,
            store: settings.todayLearningSlots,
            token: capturedToken,
            extraAuthorization: { privateAuthorization?() != false },
            now: now
        ) {
        case .committed:
            draft = TodayPrivateDraft()
            statusMessage = nil
            isActiveTransferDue = false
        case .rejected(.writeFailed), .rejected(.writeCancelled):
            statusMessage = "Could not save your response. Please try again."
        case .rejected(.alreadyCommitted):
            syncDelayedTransfer()
        case .rejected(.corruptExistingRecord):
            loadFailure = true
            statusMessage = "Private preview unavailable."
        case .rejected(.unauthorizedOrStaleToken), .rejected(.postWriteAuthorizationLost):
            loadFailure = true
            statusMessage = "Profile changed. Reopen from Today."
        case .rejected(.notScheduled), .rejected(.notYetDue), .rejected(.notUnaided),
             .rejected(.blankInput), .rejected(.overLimit), .rejected(.duplicateInFlight):
            break
        }
    }

    @MainActor
    private func submitGuidedReplay(now: Date) {
        guard !isSubmitting, !loadFailure, isAuthorizedNow, guidedDraft.canSubmit else { return }
        let capturedToken = settings.currentActivationToken
        guard settings.isTokenLive(capturedToken) else {
            loadFailure = true
            statusMessage = "Profile changed. Reopen from Today."
            return
        }
        isSubmitting = true
        defer { isSubmitting = false }

        if case .recorded = delayedState.recordGuidedReplay(
            guidedDraft.text,
            scope: transferScope,
            store: settings.todayLearningSlots,
            token: capturedToken,
            extraAuthorization: { privateAuthorization?() != false },
            now: now
        ) {
            guidedDraft = TodayPrivateDraft()
            statusMessage = nil
        }
    }
}

/// Debug-only private preview boundary for vetted inactive A2 reading and writing prompts.
struct TodayLearningPreview: View {
    let profileID: String
    var privateInput: TodayPreviewCandidateInput? = nil
    var privateAuthorization: (@MainActor () -> Bool)? = nil
    var delayedTransferNow: @MainActor () -> Date = { .now }
    @Environment(SettingsStore.self) private var settings
    @State private var delayedSyncVersion = 0
    @State private var isDelayedTransferDue = false

    private var active: Bool {
        privateAuthorization?() != false && !settings.activeProfile.isChild
            && settings.activeProfileId.utf8.elementsEqual(profileID.utf8)
            && settings.isTokenLive(settings.currentActivationToken)
    }

    var body: some View {
        Form {
            if !active {
                Text("Profile changed. Reopen from Today.")
            } else if let input = privateInput, let prompts = input.prompts {
                if !isDelayedTransferDue {
                    Section("Private text preview · No progress recorded") {
                        Text(verbatim: prompts.reader)
                        Text(verbatim: prompts.title).font(.headline)
                        Text(verbatim: prompts.passage)
                    }
                    PrivateTodayWritingSection(
                        profileID: profileID,
                        candidateID: input.candidateID,
                        revision: input.revision,
                        prompts: prompts,
                        privateAuthorization: privateAuthorization,
                        onFirstResponseCommitted: { delayedSyncVersion += 1 }
                    )
                    .id(PrivateTodayWritingIdentity(
                        profileID: profileID,
                        candidateID: input.candidateID,
                        revision: input.revision,
                        prompts: prompts
                    ))
                }
                if let probe = prompts.delayedProbe {
                    PrivateDelayedTransferSection(
                        profileID: profileID,
                        candidateID: input.candidateID,
                        revision: input.revision,
                        probe: probe,
                        syncVersion: delayedSyncVersion,
                        nowProvider: delayedTransferNow,
                        privateAuthorization: privateAuthorization,
                        isActiveTransferDue: $isDelayedTransferDue
                    )
                }
            } else {
                Text("Private preview unavailable.")
            }
        }
        .navigationTitle("Offline preview")
    }
}
#endif
