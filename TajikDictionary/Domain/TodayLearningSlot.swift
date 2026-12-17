import Foundation

/// Authoritative, process-local activation token binding a profile ID to a monotonic generation.
struct ProfileActivationToken: Codable, Equatable, Hashable, Sendable {
    let storeInstanceID: UUID
    let profileID: String
    let generation: Int64

    var isWellFormed: Bool {
        generation > 0 && !profileID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Durable scope for a single immutable first response (`profileID`, `candidateID`, `revision`).
struct TodayFirstResponseScope: Codable, Equatable, Hashable, Sendable {
    let profileID: String
    let candidateID: String
    let revision: String

    var isWellFormed: Bool {
        [profileID, candidateID, revision].allSatisfy {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

/// Immutable first response persisted for a scoped candidate revision.
struct TodayFirstAttempt: Codable, Equatable, Sendable {
    let text: String
    let submittedAt: Date

    var isValid: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && text.utf16.count <= TodayLearningSlot.maxResponseUTF16
            && submittedAt.timeIntervalSince1970.isFinite
    }
}

/// Result of restoring a durable first attempt from local storage.
enum TodayFirstAttemptLoadState: Equatable, Sendable {
    case empty
    case committed(TodayFirstAttempt)
    case corrupt
    case unauthorized
}

/// Reasons the commit-before-reveal barrier can fail closed.
enum TodayFirstAttemptCommitFailure: Equatable, Sendable {
    case unauthorizedOrStaleToken
    case blankInput
    case overLimit
    case alreadyCommitted
    case corruptExistingRecord
    case writeFailed
    case writeCancelled
    case duplicateInFlight
    case postWriteAuthorizationLost
}

/// Outcome of the commit-before-reveal barrier for a first response.
enum TodayFirstAttemptCommitOutcome: Equatable, Sendable {
    case committed(TodayFirstAttempt)
    case rejected(TodayFirstAttemptCommitFailure)
}

/// One local Today slot. Restore by key and call reduce(.resume, ...) before rendering.
/// Save the resulting value after each action. Only expose review content via the gates below.
struct TodayLearningSlot: Codable, Equatable, Sendable {
    static let maxResponseUTF16 = 2_000

    struct Key: Codable, Hashable, Sendable {
        let profileID: String
        let fixtureID: String
    }

    enum Mode: String, Codable, Sendable { case text, localPlayback }
    enum Step: String, Codable, Sendable { case reading, writing, probe }
    enum Recipe: Int, Codable, Sendable { case guided = 0, retry = 1, proceed = 2 }

    struct Attempt: Codable, Equatable, Sendable {
        let response: String
        let submittedAt: Date
    }

    enum Action: Sendable {
        case resume
        case setMode(Mode)
        case answer(questionID: String, choice: Int)
        case submitAnswers
        case edit(String)
        case submit
        case selfCheck(Recipe)
        case editProbe(String)
        case submitProbe
        case logProbeHelp
    }

    let key: Key
    private(set) var step = Step.reading
    private(set) var mode = Mode.text
    private(set) var answers: [String: Int] = [:]
    private(set) var draft = ""
    private(set) var first: Attempt?
    private(set) var review: Recipe?
    private(set) var probeDraft = ""
    private(set) var probe: Attempt?
    private(set) var probeHelpLogged = false

    init(key: Key) {
        self.key = key
    }

    var dueAt: Date? { first?.submittedAt.addingTimeInterval(7 * 86_400) }
    var showsStory: Bool { step != .probe }
    var showsExplanations: Bool { step == .writing }
    var showsModel: Bool { step == .writing && first != nil }
    var showsProbeReview: Bool { probe != nil }

    mutating func reduce(_ action: Action, for owner: Key, now: Date) {
        guard owner == key else { return }
        if step == .writing, review != nil, let dueAt, now >= dueAt {
            step = .probe
            mode = .text
        }

        switch (step, action) {
        case (.reading, .setMode(let value)):
            mode = value
        case (.reading, .answer(let id, let choice)):
            answers[id] = choice
        case (.reading, .submitAnswers) where answers.count == 3:
            step = .writing
            mode = .text
        case (.writing, .edit(let value)):
            draft = value
        case (.writing, .submit) where first == nil:
            guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  draft.utf16.count <= Self.maxResponseUTF16 else { return }
            first = Attempt(response: draft, submittedAt: now)
        case (.writing, .selfCheck(let result)) where first != nil && review == nil:
            review = result
        case (.probe, .editProbe(let value)) where probe == nil:
            probeDraft = value
        case (.probe, .submitProbe) where probe == nil:
            guard !probeDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  probeDraft.utf16.count <= Self.maxResponseUTF16 else { return }
            probe = Attempt(response: probeDraft, submittedAt: now)
        case (.probe, .logProbeHelp) where probe != nil:
            probeHelpLogged = true
        default:
            break
        }
    }
}
