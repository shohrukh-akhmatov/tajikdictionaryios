import Foundation

/// LU-04 elapsed-time prototype. Uses already vetted durable first-attempt
/// evidence and an externally reviewed new context. Does not store evidence,
/// award credit, or activate Debug content.
struct DelayedTransfer {
    private static let sevenDaysMs: Int64 = 604_800_000
    private static let responseLimit = 2_000

    struct Scope: Equatable {
        let profileID, requestID, revision: String

        fileprivate var valid: Bool {
            [profileID, requestID, revision].allSatisfy { DelayedTransfer.nonblank($0) }
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.profileID.utf8.elementsEqual(rhs.profileID.utf8)
                && lhs.requestID.utf8.elementsEqual(rhs.requestID.utf8)
                && lhs.revision.utf8.elementsEqual(rhs.revision.utf8)
        }
    }

    struct VettedFirst {
        let scope: Scope
        let attemptID, originalContextID: String
        let submittedAtMs: Int64
    }

    struct VettedProbe {
        let scope: Scope
        let unseenContextID, prompt: String
        let sameSkillAndUnseenReviewed: Bool
    }

    struct Evidence {
        let scope: Scope
        let firstAttemptID, probeContextID, originalResponse: String
        let submittedAtMs: Int64
    }

    private let first: VettedFirst
    private let probe: VettedProbe
    private let dueAtMs: Int64
    private let evidence: Evidence?

    private init(first: VettedFirst, probe: VettedProbe, dueAtMs: Int64, evidence: Evidence?) {
        self.first = first
        self.probe = probe
        self.dueAtMs = dueAtMs
        self.evidence = evidence
    }

    static func create(first: VettedFirst, probe: VettedProbe) -> Self? {
        let (due, overflow) = first.submittedAtMs.addingReportingOverflow(sevenDaysMs)
        guard !overflow, first.submittedAtMs > 0, first.scope.valid, first.scope == probe.scope,
              nonblank(first.attemptID), nonblank(first.originalContextID), nonblank(probe.unseenContextID),
              nonblank(probe.prompt), probe.sameSkillAndUnseenReviewed,
              !first.originalContextID.utf8.elementsEqual(probe.unseenContextID.utf8) else { return nil }
        return Self(first: first, probe: probe, dueAtMs: due, evidence: nil)
    }

    func prompt(currentScope: Scope, nowMs: Int64) -> String? {
        guard currentScope == first.scope, nowMs >= dueAtMs, evidence == nil else { return nil }
        return probe.prompt
    }

    /// First-wins when reduced against latest state. Caller must serialize/atomically
    /// commit the transition before acknowledging; a stale copy is not authority.
    func submit(currentScope: Scope, nowMs: Int64, response: String, wasUnaided: Bool) -> Self {
        guard wasUnaided, prompt(currentScope: currentScope, nowMs: nowMs) != nil,
              response.utf16.count <= Self.responseLimit, Self.nonblank(response) else { return self }
        return Self(first: first, probe: probe, dueAtMs: dueAtMs,
                    evidence: Evidence(scope: first.scope, firstAttemptID: first.attemptID, probeContextID: probe.unseenContextID,
                                       originalResponse: response, submittedAtMs: nowMs))
    }

    func committed(currentScope: Scope) -> Evidence? {
        currentScope == first.scope ? evidence : nil
    }

    private static func nonblank(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x0009...0x000D, 0x0020, 0x0085, 0x00A0, 0x1680, 0x2000...0x200A,
                 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
                return false
            default:
                return true
            }
        }
    }
}
