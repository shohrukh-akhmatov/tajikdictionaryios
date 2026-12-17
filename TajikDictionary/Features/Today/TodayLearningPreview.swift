#if DEBUG
import Foundation
import SwiftUI

/// Optional local/test input. References and stories must come from independently
/// verified private preflight, never from the candidate document itself.
struct TodayPreviewCandidateInput {
    let data: Data
    let expected: TodayCandidate.References
    let vettedStories: [GradedStory]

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

/// One non-durable first response. Deliberately no persistence hooks or scoring.
struct TodayPrivateFirstResponse {
    static let maxUTF16 = 2_000
    private(set) var first: String?
    private(set) var revealedReview: TodayPreviewCandidateInput.SelfReview?

    mutating func revealSelfReview(_ authored: TodayPreviewCandidateInput.SelfReview?) {
        guard first != nil, revealedReview == nil, let authored else { return }
        revealedReview = authored
    }

    @discardableResult
    mutating func submit(_ draft: String) -> Bool {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard first == nil, !trimmed.isEmpty, draft.utf16.count <= Self.maxUTF16 else { return false }
        first = draft
        return true
    }
}

/// One answer per live Today owner-preview session and exact route identity.
struct TodayPrivateScopedResponse {
    private var identity: TodayActionChoices.Identity?
    private var response = TodayPrivateFirstResponse()

    mutating func open(_ route: TodayActionChoices.Identity) {
        if identity != route {
            identity = route
            response = TodayPrivateFirstResponse()
        }
    }

    func current(_ route: TodayActionChoices.Identity) -> TodayPrivateFirstResponse? {
        identity == route ? response : nil
    }

    @discardableResult
    mutating func submit(_ draft: String, route: TodayActionChoices.Identity) -> Bool {
        guard identity == route else { return false }
        return response.submit(draft)
    }

    mutating func clear() {
        identity = nil
        response = TodayPrivateFirstResponse()
    }
}

struct TodayPrivateResponseAccess {
    let current: @MainActor () -> TodayPrivateFirstResponse?
    let submit: @MainActor (String) -> Bool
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
    let revision: Data
    let prompts: TodayPreviewCandidateInput.Prompts
}

private enum PrivateWritingStatus {
    case locked, reviewOpened

    func text(_ language: AppLanguage) -> String {
        let copy: (tg: String, ru: String, en: String, uz: String)
        switch self {
        case .locked:
            copy = ("Ҷавоби аввал дигар тағйир намеёбад.", "Первый ответ зафиксирован.",
                    "First response locked.", "Birinchi javobni endi oʻzgartirib boʻlmaydi.")
        case .reviewOpened:
            copy = ("Худсанҷӣ кушода шуд.", "Самопроверка открыта.",
                    "Self-review opened.", "Oʻzini tekshirish ochildi.")
        }
        switch language {
        case .tajik: return copy.tg
        case .russian: return copy.ru
        case .english: return copy.en
        case .uzbek: return copy.uz
        }
    }
}

private struct PrivateTodayWritingSection: View {
    let profileID: String
    let prompts: TodayPreviewCandidateInput.Prompts
    let privateAuthorization: @MainActor () -> Bool
    let access: TodayPrivateResponseAccess

    @Environment(SettingsStore.self) private var settings
    @State private var draft = TodayPrivateDraft()
    @State private var revealedReview: TodayPreviewCandidateInput.SelfReview?

    private var draftBinding: Binding<String> {
        Binding(get: { draft.text }, set: { proposed in
            guard let response = access.current(), response.first == nil, privateAuthorization(), !settings.activeProfile.isChild,
                  settings.activeProfileId.utf8.elementsEqual(profileID.utf8) else { return }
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
            if let response = access.current(), let first = response.first {
                Text(verbatim: PrivateWritingStatus.locked.text(settings.appLanguage))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: first).textSelection(.enabled)
                Text("Kept only in this Today view · No score or credit").foregroundStyle(.secondary)
                if let review = revealedReview {
                    Text("Худсанҷӣ · намуна, на баҳо")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text(verbatim: review.example)
                    Text("Шарҳ ба ин намуна аст, на ба ҷавоби шумо.").font(.caption)
                    Text(verbatim: review.feedbackTg)
                    Text("Ҷавоби дигар ҳам метавонад дуруст бошад.").font(.caption)
                } else if let authored = prompts.selfReview {
                    Button("Кушодани намуна барои худсанҷӣ") {
                        guard privateAuthorization(), !settings.activeProfile.isChild,
                              settings.activeProfileId.utf8.elementsEqual(profileID.utf8),
                              revealedReview == nil, access.current()?.first != nil else { return }
                        revealedReview = authored
                        AccessibilityNotification.Announcement(
                            PrivateWritingStatus.reviewOpened.text(settings.appLanguage)
                        ).post()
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
                Button("Submit first response") {
                    guard privateAuthorization(), !settings.activeProfile.isChild,
                          settings.activeProfileId.utf8.elementsEqual(profileID.utf8),
                          draft.canSubmit, access.submit(draft.text) else { return }
                    draft = TodayPrivateDraft()
                    AccessibilityNotification.Announcement(
                        PrivateWritingStatus.locked.text(settings.appLanguage)
                    ).post()
                }
                .disabled(!draft.canSubmit)
            }
        }
        .onDisappear {
            draft = TodayPrivateDraft()
            revealedReview = nil
        }
    }
}

// Synthetic progress only; the private display path never enters this reducer.
@MainActor
struct PreviewLesson {
    typealias Slot = TodayLearningSlot
    let store: TodayLearningSlotStore
    let profileID: String

    var key: Slot.Key { .init(profileID: profileID, fixtureID: "debug.library.v1") }

    // Compare before applying a delayed binding or button callback. Never merge drafts.
    func apply(_ action: Slot.Action, from snapshot: Slot?, now: Date) -> Slot? {
        var current = store.restore(for: key, now: now) ?? Slot(key: key)
        if var expected = snapshot {
            expected.reduce(.resume, for: key, now: now)
            guard expected == current else { return nil }
        }
        current.reduce(action, for: key, now: now)
        current.reduce(.resume, for: key, now: now)
        return store.save(current, for: key) ? current : nil
    }
}

struct TodayLearningPreview: View {
    typealias Slot = TodayLearningSlot
    let profileID: String
    var privateInput: TodayPreviewCandidateInput? = nil
    var privateAuthorization: (@MainActor () -> Bool)? = nil
    var privateResponseAccess: TodayPrivateResponseAccess? = nil
    @Environment(SettingsStore.self) private var settings
    @Environment(\.scenePhase) private var phase
    @State private var slot: Slot?
    @State private var failed = false

    private var active: Bool {
        (privateInput == nil || privateAuthorization?() == true) && !settings.activeProfile.isChild
            && settings.activeProfileId.utf8.elementsEqual(profileID.utf8)
    }

    var body: some View {
        Form {
            if !active {
                Text("Profile changed. Reopen from Today.")
            } else if let input = privateInput, let prompts = input.prompts,
                      let authorization = privateAuthorization, let access = privateResponseAccess,
                      access.current() != nil {
                Section("Private text preview · No progress recorded") {
                    Text(verbatim: prompts.reader)
                    Text(verbatim: prompts.title).font(.headline)
                    Text(verbatim: prompts.passage)
                }
                PrivateTodayWritingSection(
                    profileID: profileID, prompts: prompts, privateAuthorization: authorization, access: access
                )
                    .id(PrivateTodayWritingIdentity(profileID: profileID, revision: input.data, prompts: prompts))
            } else if privateInput != nil {
                Text("Private preview unavailable.")
            } else if failed {
                Text("Progress changed or could not be saved.")
                Button("Reload saved work") { send(.resume, nil) }
            } else if let slot {
                switch slot.step {
                case .reading: reading(slot)
                case .writing: writing(slot)
                case .probe: probe(slot)
                }
            }
        }
        .navigationTitle("Offline preview")
        .onAppear { send(.resume, nil) }
        .onChange(of: phase) {
            if phase == .active { send(.resume, nil) }
        }
        .task(id: slot?.review) {
            guard let slot, slot.step == .writing, slot.review != nil,
                  let due = slot.dueAt else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow)))
                try Task.checkCancellation()
                send(.resume, nil)
            } catch { return }
        }
    }

    private func send(_ action: Slot.Action, _ snapshot: Slot?) {
        guard active, privateInput == nil else { return }
        let lesson = PreviewLesson(store: settings.todayLearningSlots, profileID: profileID)
        slot = lesson.apply(action, from: snapshot, now: .now)
        failed = slot == nil
    }

    private let story = "At the library, Jo asks, “Could I borrow a map for my walk?” The librarian finds one in a drawer."

    @ViewBuilder private func reading(_ s: Slot) -> some View {
        Section("Text only · No penalty") { Text(story) }
        question(s, "place", "Where is Jo?", ["Library", "School"])
        question(s, "item", "What does Jo need?", ["Book", "Map"])
        question(s, "reason", "What is Jo planning?", ["Walk", "Swim"])
        Button("Submit answers") { send(.submitAnswers, s) }
            .disabled(s.answers.count != 3)
    }

    private func question(_ s: Slot, _ id: String, _ title: String, _ options: [String]) -> some View {
        Section(title) {
            ForEach(options.indices, id: \.self) { index in
                Button {
                    send(.answer(questionID: id, choice: index), s)
                } label: {
                    Label(options[index], systemImage: s.answers[id] == index ? "checkmark.circle.fill" : "circle")
                        .frame(minHeight: 44)
                }
                .accessibilityLabel("\(title) \(options[index])")
                .accessibilityAddTraits(s.answers[id] == index ? .isSelected : [])
            }
        }
    }

    @ViewBuilder private func writing(_ s: Slot) -> some View {
        Section("Reread") { Text(story) }
        Section("Ask a friend to lend you a lamp. Explain why.") {
            TextField("Your message", text: Binding(
                get: { slot?.draft ?? "" }, set: { value in
                    if let current = slot, current.first == s.first { send(.edit(value), current) }
                }
            ), axis: .vertical)
            if s.first == nil {
                Button("Submit first response") { send(.submit, s) }
                    .disabled(s.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        if s.showsModel, let first = s.first {
            Section("First response") { Text(first.response) }
            Section("Reading review") {
                Text(s.answers["place"] == 0 ? "Correct location." : "Jo goes to the library.")
                Text(s.answers["item"] == 1 ? "Correct item." : "Jo asks for a map.")
                Text(s.answers["reason"] == 0 ? "Correct plan." : "Jo needs directions for a walk.")
            }
            Section("Self-check") {
                Text("Model: Could I borrow your lamp to finish my drawing?")
                Text("Did you use Could I + verb, name the lamp and explain why? Compare meaning in your own words.")
                if let review = s.review {
                    switch review {
                    case .guided: Text("Build a revision above using Could I … because …")
                    case .retry: Text("Revise above to add the missing detail or form.")
                    case .proceed: Text("Continue your usual practice.")
                    }
                    if let due = s.dueAt { Text("Memory check scheduled for \(due.formatted())") }
                } else {
                    Button("I need help making a request") { send(.selfCheck(.guided), s) }
                    Button("I missed a detail or form") { send(.selfCheck(.retry), s) }
                    Button("I included all three") { send(.selfCheck(.proceed), s) }
                }
            }
        }
    }

    @ViewBuilder private func probe(_ s: Slot) -> some View {
        Section("From memory, ask to use a garden for a party. Include the date.") {
            if s.showsProbeReview, let attempt = s.probe {
                Text(attempt.response)
                Text("Check for Could I + verb, the garden, the party and the date.")
                if s.probeHelpLogged {
                    Text("Help recorded")
                } else {
                    Button("Record that I used help") { send(.logProbeHelp, s) }
                }
            } else {
                TextField("Your answer", text: Binding(
                    get: { slot?.probeDraft ?? "" }, set: { value in
                        if let current = slot, current.probe == nil { send(.editProbe(value), current) }
                    }
                ), axis: .vertical)
                Button("Submit memory check") { send(.submitProbe, s) }
                    .disabled(s.probeDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}
#endif
