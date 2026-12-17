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

    struct Prompts: Hashable {
        let title, passage, reader, write, supportTg: String
        let selfReview: SelfReview?
    }

    var prompts: Prompts? {
        guard data.count <= 32_768,
              let candidate = try? TodayCandidate.decode(data, expected: expected, stories: vettedStories),
              let story = vettedStories.first(where: { $0.id == candidate.references.storyID }),
              !story.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !story.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Prompts(title: story.title, passage: story.text, reader: candidate.reader,
                       write: candidate.write, supportTg: candidate.supportTg,
                       selfReview: selfReview(candidate: candidate))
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

/// Debug-only private preview boundary for vetted inactive A2 reading and writing prompts.
struct TodayLearningPreview: View {
    let profileID: String
    var privateInput: TodayPreviewCandidateInput? = nil
    var privateAuthorization: (@MainActor () -> Bool)? = nil
    @Environment(SettingsStore.self) private var settings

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
                    privateAuthorization: privateAuthorization
                )
                .id(PrivateTodayWritingIdentity(
                    profileID: profileID,
                    candidateID: input.candidateID,
                    revision: input.revision,
                    prompts: prompts
                ))
            } else {
                Text("Private preview unavailable.")
            }
        }
        .navigationTitle("Offline preview")
    }
}
#endif
