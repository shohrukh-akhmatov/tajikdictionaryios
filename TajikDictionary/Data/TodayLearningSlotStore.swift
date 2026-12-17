import Foundation

/// Shares SettingsStore's defaults and serializes local read/check/write operations.
@MainActor
final class TodayLearningSlotStore {
    enum CommitWriteResult: Equatable, Sendable {
        case written
        case failed
        case cancelled
    }

    /// Injectable synchronous atomic commit hook for fault testing.
    typealias CommitHook = @MainActor (
        _ storageKey: String,
        _ data: Data,
        _ performAtomicWrite: () -> Void
    ) -> CommitWriteResult

    /// Injectable callback-based commit hook for duplicate-callback and cancellation tests.
    typealias AsyncCommitHook = @MainActor (
        _ storageKey: String,
        _ data: Data,
        _ performAtomicWrite: @escaping @MainActor () -> Void,
        _ finish: @escaping @MainActor (CommitWriteResult) -> Void
    ) -> Void

    private struct Record: Codable {
        let version: Int
        let slot: TodayLearningSlot
    }

    private struct FirstResponseRecord: Codable, Equatable {
        let version: Int
        let scope: TodayFirstResponseScope
        let firstAttempt: TodayFirstAttempt
    }

    private struct DelayedTransferRecord: Codable, Equatable {
        let version: Int
        let scope: DelayedTransfer.Scope
        let transfer: DelayedTransfer
    }

    private enum PreparedCommit {
        case ready(
            storageKey: String,
            capturedToken: ProfileActivationToken,
            attempt: TodayFirstAttempt,
            encodedData: Data
        )
        case failure(TodayFirstAttemptCommitFailure)
    }

    private let defaults: UserDefaults
    private let currentTokenProvider: @MainActor () -> ProfileActivationToken?
    private let isTokenLiveCheck: @MainActor (ProfileActivationToken) -> Bool
    private let commitHook: CommitHook?
    private var inFlightFirstResponseKeys: Set<String> = []
    private var inFlightDelayedTransferKeys: Set<String> = []

    init(
        defaults: UserDefaults,
        currentToken: @escaping @MainActor () -> ProfileActivationToken?,
        isTokenLive: @escaping @MainActor (ProfileActivationToken) -> Bool,
        commitHook: CommitHook? = nil
    ) {
        self.defaults = defaults
        self.currentTokenProvider = currentToken
        self.isTokenLiveCheck = isTokenLive
        self.commitHook = commitHook
    }

    convenience init(defaults: UserDefaults, activeProfileID: @escaping @MainActor () -> String) {
        let fallbackStoreID = UUID().uuidString
        self.init(
            defaults: defaults,
            currentToken: {
                let profileID = activeProfileID()
                guard !profileID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return ProfileActivationToken(storeInstanceID: fallbackStoreID, profileID: profileID, generation: 1)
            },
            isTokenLive: { token in
                token.storeInstanceID == fallbackStoreID
                    && token.generation == 1
                    && token.profileID.utf8.elementsEqual(activeProfileID().utf8)
            }
        )
    }

    private func prefix(for profileID: String) -> String {
        "today_learning_slot." + Data(profileID.utf8).base64EncodedString() + "."
    }

    private func firstResponsePrefix(for profileID: String) -> String {
        "today_first_response." + Data(profileID.utf8).base64EncodedString() + "."
    }

    private func delayedTransferPrefix(for profileID: String) -> String {
        "today_delayed_transfer." + Data(profileID.utf8).base64EncodedString() + "."
    }

    func removeSlots(forDeletedProfile profileID: String) {
        let slotScope = prefix(for: profileID)
        let firstScope = firstResponsePrefix(for: profileID)
        let delayedScope = delayedTransferPrefix(for: profileID)
        for name in defaults.dictionaryRepresentation().keys
        where name.hasPrefix(slotScope) || name.hasPrefix(firstScope) || name.hasPrefix(delayedScope) {
            defaults.removeObject(forKey: name)
        }
    }

    // Base64 components cannot contain the separator. Keep the key stable across versions.
    private func storageKey(_ key: TodayLearningSlot.Key) -> String? {
        let parts = [key.profileID, key.fixtureID]
        guard parts.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              let token = currentTokenProvider(),
              token.profileID.utf8.elementsEqual(key.profileID.utf8),
              isTokenLiveCheck(token) else {
            return nil
        }
        return prefix(for: key.profileID) + Data(key.fixtureID.utf8).base64EncodedString()
    }

    private func firstResponseStorageKey(for scope: TodayFirstResponseScope) -> String? {
        guard scope.isWellFormed else { return nil }
        return firstResponsePrefix(for: scope.profileID)
            + Data(scope.candidateID.utf8).base64EncodedString()
            + "."
            + Data(scope.revision.utf8).base64EncodedString()
    }

    private func delayedTransferStorageKey(for scope: DelayedTransfer.Scope) -> String? {
        guard scope.valid else { return nil }
        return delayedTransferPrefix(for: scope.profileID)
            + Data(scope.requestID.utf8).base64EncodedString()
            + "."
            + Data(scope.revision.utf8).base64EncodedString()
    }

    private func decode(_ value: Any, for name: String) -> TodayLearningSlot? {
        guard let data = value as? Data,
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.version == 1, storageKey(record.slot.key) == name,
              record.slot.isConsistent else { return nil }
        return record.slot
    }

    private func decodeFirstResponse(_ value: Any, for scope: TodayFirstResponseScope) -> FirstResponseRecord? {
        guard let data = value as? Data,
              let record = try? JSONDecoder().decode(FirstResponseRecord.self, from: data),
              record.version == 1,
              record.scope == scope,
              record.scope.isWellFormed,
              record.firstAttempt.isValid else {
            return nil
        }
        return record
    }

    private func decodeDelayedTransfer(_ value: Any, for scope: DelayedTransfer.Scope) -> DelayedTransferRecord? {
        guard let data = value as? Data,
              let record = try? JSONDecoder().decode(DelayedTransferRecord.self, from: data),
              record.version == 1,
              record.scope == scope,
              record.transfer.first.scope == scope,
              record.transfer.isConsistent else {
            return nil
        }
        return record
    }

    /// Resume in memory only. Save after handling the action as usual.
    func restore(for key: TodayLearningSlot.Key, now: Date) -> TodayLearningSlot? {
        guard let name = storageKey(key), let value = defaults.object(forKey: name),
              var slot = decode(value, for: name) else { return nil }
        slot.reduce(.resume, for: key, now: now)
        return slot
    }

    /// Refuse unknown formats, corrupt data and stale snapshots without clearing progress.
    func save(_ slot: TodayLearningSlot, for key: TodayLearningSlot.Key) -> Bool {
        guard let name = storageKey(key), storageKey(slot.key) == name,
              slot.isConsistent else { return false }
        if let value = defaults.object(forKey: name) {
            guard let old = decode(value, for: name),
                  old.first == nil || old.first == slot.first,
                  old.review == nil || old.review == slot.review,
                  old.probe == nil || old.probe == slot.probe,
                  !old.probeHelpLogged || slot.probeHelpLogged,
                  old.step == .reading || slot.step != .reading,
                  old.step != .probe || slot.step == .probe else { return false }
        }
        guard let data = try? JSONEncoder().encode(Record(version: 1, slot: slot)) else { return false }
        defaults.set(data, forKey: name)
        return true
    }

    // MARK: - LU-03 Durable First Response & Commit-Before-Reveal Barrier

    /// Restores an immutable first attempt scoped by `(profileID, candidateID, revision)`.
    /// Fails closed on stale tokens, ineligible profiles, or corrupt stored records.
    func loadFirstAttempt(
        for scope: TodayFirstResponseScope,
        token: ProfileActivationToken? = nil,
        extraAuthorization: (@MainActor () -> Bool)? = nil
    ) -> TodayFirstAttemptLoadState {
        guard isAuthorized(scope: scope, token: token, extraAuthorization: extraAuthorization) != nil,
              let key = firstResponseStorageKey(for: scope) else {
            return .unauthorized
        }
        guard let existing = defaults.object(forKey: key) else {
            return .empty
        }
        guard let record = decodeFirstResponse(existing, for: scope) else {
            return .corrupt
        }
        return .committed(record.firstAttempt)
    }

    /// Commits one immutable first response synchronously with pre-write checks, atomic write,
    /// and a post-write authorization recheck before unlocking self-review.
    @discardableResult
    func commitFirstAttempt(
        text: String,
        scope: TodayFirstResponseScope,
        token: ProfileActivationToken? = nil,
        extraAuthorization: (@MainActor () -> Bool)? = nil,
        now: Date = .now
    ) -> TodayFirstAttemptCommitOutcome {
        switch prepareCommit(
            text: text,
            scope: scope,
            token: token,
            extraAuthorization: extraAuthorization,
            now: now
        ) {
        case .failure(let reason):
            return .rejected(reason)
        case .ready(let storageKey, let capturedToken, let attempt, let encodedData):
            inFlightFirstResponseKeys.insert(storageKey)
            defer { inFlightFirstResponseKeys.remove(storageKey) }

            let performAtomicWrite: @MainActor () -> Void = {
                self.defaults.set(encodedData, forKey: storageKey)
            }
            let writeResult: CommitWriteResult
            if let commitHook {
                writeResult = commitHook(storageKey, encodedData, performAtomicWrite)
            } else {
                performAtomicWrite()
                writeResult = .written
            }

            return finalizePostWrite(
                writeResult: writeResult,
                storageKey: storageKey,
                encodedData: encodedData,
                attempt: attempt,
                capturedToken: capturedToken,
                extraAuthorization: extraAuthorization
            )
        }
    }

    /// Callback-based commit path with duplicate-callback suppression and post-write recheck.
    func commitFirstAttempt(
        text: String,
        scope: TodayFirstResponseScope,
        token: ProfileActivationToken? = nil,
        extraAuthorization: (@MainActor () -> Bool)? = nil,
        now: Date = .now,
        asyncHook: AsyncCommitHook,
        completion: @escaping @MainActor (TodayFirstAttemptCommitOutcome) -> Void
    ) {
        switch prepareCommit(
            text: text,
            scope: scope,
            token: token,
            extraAuthorization: extraAuthorization,
            now: now
        ) {
        case .failure(let reason):
            completion(.rejected(reason))
        case .ready(let storageKey, let capturedToken, let attempt, let encodedData):
            inFlightFirstResponseKeys.insert(storageKey)
            var didFinish = false

            let performAtomicWrite: @MainActor () -> Void = {
                self.defaults.set(encodedData, forKey: storageKey)
            }

            asyncHook(storageKey, encodedData, performAtomicWrite) { writeResult in
                guard !didFinish else {
                    // Fail closed on duplicate completion callbacks: never re-deliver success.
                    return
                }
                didFinish = true
                self.inFlightFirstResponseKeys.remove(storageKey)

                let outcome = self.finalizePostWrite(
                    writeResult: writeResult,
                    storageKey: storageKey,
                    encodedData: encodedData,
                    attempt: attempt,
                    capturedToken: capturedToken,
                    extraAuthorization: extraAuthorization
                )
                completion(outcome)
            }
        }
    }

    private func isAuthorized(
        scope: TodayFirstResponseScope,
        token: ProfileActivationToken?,
        extraAuthorization: (@MainActor () -> Bool)?
    ) -> ProfileActivationToken? {
        guard scope.isWellFormed,
              let resolved = token ?? currentTokenProvider(),
              resolved.isWellFormed,
              resolved.profileID.utf8.elementsEqual(scope.profileID.utf8),
              isTokenLiveCheck(resolved),
              extraAuthorization?() ?? true else {
            return nil
        }
        return resolved
    }

    private func prepareCommit(
        text: String,
        scope: TodayFirstResponseScope,
        token: ProfileActivationToken?,
        extraAuthorization: (@MainActor () -> Bool)?,
        now: Date
    ) -> PreparedCommit {
        guard let capturedToken = isAuthorized(
            scope: scope,
            token: token,
            extraAuthorization: extraAuthorization
        ), let storageKey = firstResponseStorageKey(for: scope) else {
            return .failure(.unauthorizedOrStaleToken)
        }

        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.blankInput)
        }
        guard text.utf16.count <= TodayLearningSlot.maxResponseUTF16 else {
            return .failure(.overLimit)
        }
        guard !inFlightFirstResponseKeys.contains(storageKey) else {
            return .failure(.duplicateInFlight)
        }

        if let existing = defaults.object(forKey: storageKey) {
            if decodeFirstResponse(existing, for: scope) != nil {
                return .failure(.alreadyCommitted)
            }
            return .failure(.corruptExistingRecord)
        }

        let attempt = TodayFirstAttempt(text: text, submittedAt: now)
        guard attempt.isValid,
              let encodedData = try? JSONEncoder().encode(
                  FirstResponseRecord(version: 1, scope: scope, firstAttempt: attempt)
              ) else {
            return .failure(.writeFailed)
        }

        return .ready(
            storageKey: storageKey,
            capturedToken: capturedToken,
            attempt: attempt,
            encodedData: encodedData
        )
    }

    private func finalizePostWrite(
        writeResult: CommitWriteResult,
        storageKey: String,
        encodedData: Data,
        attempt: TodayFirstAttempt,
        capturedToken: ProfileActivationToken,
        extraAuthorization: (@MainActor () -> Bool)?
    ) -> TodayFirstAttemptCommitOutcome {
        switch writeResult {
        case .failed:
            return .rejected(.writeFailed)
        case .cancelled:
            return .rejected(.writeCancelled)
        case .written:
            guard defaults.data(forKey: storageKey) == encodedData else {
                return .rejected(.writeFailed)
            }
            // Post-write authorization recheck: if the epoch/generation rotated or eligibility
            // was lost during the commit, refuse success while preserving the committed record.
            guard isTokenLiveCheck(capturedToken), extraAuthorization?() ?? true else {
                return .rejected(.postWriteAuthorizationLost)
            }
            return .committed(attempt)
        }
    }

    // MARK: - LU-04 Seven-Day Delayed Transfer Storage & Fencing

    /// Restores a durable D7 delayed transfer record scoped by `(profileID, requestID, revision)`.
    /// Fails closed on stale tokens, ineligible profiles, or corrupt stored payloads.
    func loadDelayedTransfer(
        for scope: DelayedTransfer.Scope,
        token: ProfileActivationToken? = nil,
        extraAuthorization: (@MainActor () -> Bool)? = nil
    ) -> DelayedTransferLoadState {
        guard isAuthorized(scope: scope.firstResponseScope, token: token, extraAuthorization: extraAuthorization) != nil,
              let key = delayedTransferStorageKey(for: scope) else {
            return .unauthorized
        }
        guard let existing = defaults.object(forKey: key) else {
            return .empty
        }
        guard let record = decodeDelayedTransfer(existing, for: scope) else {
            return .corrupt
        }
        return .scheduled(record.transfer)
    }

    /// Creates and persists a deduplicated D7 delayed transfer schedule from Packet 2's saved
    /// qualifying `TodayFirstAttempt`. Never mutates `today_first_response.*` or overwrites an
    /// existing schedule's initial timestamp or due date.
    @discardableResult
    func scheduleDelayedTransferFromSavedFirstAttempt(
        for scope: TodayFirstResponseScope,
        originalContextID: String,
        attemptID: String? = nil,
        probe: DelayedTransfer.VettedProbe,
        token: ProfileActivationToken? = nil,
        extraAuthorization: (@MainActor () -> Bool)? = nil
    ) -> DelayedTransferScheduleOutcome {
        switch loadFirstAttempt(for: scope, token: token, extraAuthorization: extraAuthorization) {
        case .unauthorized:
            return .rejected(.unauthorizedOrStaleToken)
        case .corrupt:
            return .rejected(.corruptExistingRecord)
        case .empty:
            return .rejected(.noSavedFirstAttempt)
        case .committed(let attempt):
            guard let first = DelayedTransfer.VettedFirst.fromSavedFirstAttempt(
                attempt,
                scope: scope,
                originalContextID: originalContextID,
                attemptID: attemptID
            ) else {
                return .rejected(.nonQualifyingOrInvalidInput)
            }
            return scheduleDelayedTransfer(
                first: first,
                probe: probe,
                token: token,
                extraAuthorization: extraAuthorization
            )
        }
    }

    /// Creates and persists a deduplicated D7 delayed transfer schedule from a vetted qualifying attempt.
    /// Retries for the same scope return `.alreadyScheduled` with the original `submittedAtMs` and `dueAtMs` intact.
    @discardableResult
    func scheduleDelayedTransfer(
        first: DelayedTransfer.VettedFirst,
        probe: DelayedTransfer.VettedProbe,
        token: ProfileActivationToken? = nil,
        extraAuthorization: (@MainActor () -> Bool)? = nil
    ) -> DelayedTransferScheduleOutcome {
        guard let capturedToken = isAuthorized(
            scope: first.scope.firstResponseScope,
            token: token,
            extraAuthorization: extraAuthorization
        ), let storageKey = delayedTransferStorageKey(for: first.scope) else {
            return .rejected(.unauthorizedOrStaleToken)
        }

        guard let created = DelayedTransfer.create(first: first, probe: probe) else {
            return .rejected(.nonQualifyingOrInvalidInput)
        }
        guard !inFlightDelayedTransferKeys.contains(storageKey) else {
            return .rejected(.duplicateInFlight)
        }

        if let existing = defaults.object(forKey: storageKey) {
            if let existingRecord = decodeDelayedTransfer(existing, for: first.scope) {
                return .alreadyScheduled(existingRecord.transfer)
            }
            return .rejected(.corruptExistingRecord)
        }

        guard let encodedData = try? JSONEncoder().encode(
            DelayedTransferRecord(version: 1, scope: first.scope, transfer: created)
        ) else {
            return .rejected(.writeFailed)
        }

        inFlightDelayedTransferKeys.insert(storageKey)
        defer { inFlightDelayedTransferKeys.remove(storageKey) }

        switch performFencedWrite(
            storageKey: storageKey,
            encodedData: encodedData,
            capturedToken: capturedToken,
            extraAuthorization: extraAuthorization
        ) {
        case .succeeded:
            return .created(created)
        case .writeFailed:
            return .rejected(.writeFailed)
        case .writeCancelled:
            return .rejected(.writeCancelled)
        case .postWriteAuthorizationLost:
            return .rejected(.postWriteAuthorizationLost)
        }
    }

    /// Commits a single immutable, unaided D7 delayed transfer response in a separate durable record.
    /// Rejects non-unaided, premature, blank, over-limit, duplicate, or stale-token attempts.
    @discardableResult
    func commitDelayedTransfer(
        response: String,
        scope: DelayedTransfer.Scope,
        wasUnaided: Bool = true,
        token: ProfileActivationToken? = nil,
        extraAuthorization: (@MainActor () -> Bool)? = nil,
        nowMs: Int64
    ) -> DelayedTransferCommitOutcome {
        guard let capturedToken = isAuthorized(
            scope: scope.firstResponseScope,
            token: token,
            extraAuthorization: extraAuthorization
        ), let storageKey = delayedTransferStorageKey(for: scope) else {
            return .rejected(.unauthorizedOrStaleToken)
        }

        guard wasUnaided else {
            return .rejected(.notUnaided)
        }
        guard !inFlightDelayedTransferKeys.contains(storageKey) else {
            return .rejected(.duplicateInFlight)
        }
        guard let existing = defaults.object(forKey: storageKey) else {
            return .rejected(.notScheduled)
        }
        guard let existingRecord = decodeDelayedTransfer(existing, for: scope) else {
            return .rejected(.corruptExistingRecord)
        }
        guard existingRecord.transfer.evidence == nil else {
            return .rejected(.alreadyCommitted)
        }
        guard nowMs >= existingRecord.transfer.dueAtMs else {
            return .rejected(.notYetDue)
        }
        guard DelayedTransfer.nonblank(response) else {
            return .rejected(.blankInput)
        }
        guard response.utf16.count <= DelayedTransfer.responseLimit else {
            return .rejected(.overLimit)
        }

        let updated = existingRecord.transfer.submit(
            currentScope: scope,
            nowMs: nowMs,
            response: response,
            wasUnaided: true
        )
        guard updated.evidence != nil,
              let encodedData = try? JSONEncoder().encode(
                  DelayedTransferRecord(version: 1, scope: scope, transfer: updated)
              ) else {
            return .rejected(.writeFailed)
        }

        inFlightDelayedTransferKeys.insert(storageKey)
        defer { inFlightDelayedTransferKeys.remove(storageKey) }

        switch performFencedWrite(
            storageKey: storageKey,
            encodedData: encodedData,
            capturedToken: capturedToken,
            extraAuthorization: extraAuthorization
        ) {
        case .succeeded:
            return .committed(updated)
        case .writeFailed:
            return .rejected(.writeFailed)
        case .writeCancelled:
            return .rejected(.writeCancelled)
        case .postWriteAuthorizationLost:
            return .rejected(.postWriteAuthorizationLost)
        }
    }

    @discardableResult
    func commitDelayedTransfer(
        response: String,
        scope: DelayedTransfer.Scope,
        wasUnaided: Bool = true,
        token: ProfileActivationToken? = nil,
        extraAuthorization: (@MainActor () -> Bool)? = nil,
        now: Date = .now
    ) -> DelayedTransferCommitOutcome {
        commitDelayedTransfer(
            response: response,
            scope: scope,
            wasUnaided: wasUnaided,
            token: token,
            extraAuthorization: extraAuthorization,
            nowMs: DelayedTransfer.epochMs(for: now)
        )
    }

    /// Records a guided replay separately from independent unaided delayed transfer evidence.
    /// Never sets or mutates `evidence` and never reopens an already completed transfer.
    @discardableResult
    func recordDelayedTransferGuidedReplay(
        response: String,
        scope: DelayedTransfer.Scope,
        token: ProfileActivationToken? = nil,
        extraAuthorization: (@MainActor () -> Bool)? = nil,
        nowMs: Int64
    ) -> DelayedTransferGuidedReplayOutcome {
        guard let capturedToken = isAuthorized(
            scope: scope.firstResponseScope,
            token: token,
            extraAuthorization: extraAuthorization
        ), let storageKey = delayedTransferStorageKey(for: scope) else {
            return .rejected(.unauthorizedOrStaleToken)
        }

        guard !inFlightDelayedTransferKeys.contains(storageKey) else {
            return .rejected(.duplicateInFlight)
        }
        guard let existing = defaults.object(forKey: storageKey) else {
            return .rejected(.notScheduled)
        }
        guard let existingRecord = decodeDelayedTransfer(existing, for: scope) else {
            return .rejected(.corruptExistingRecord)
        }
        guard existingRecord.transfer.evidence != nil || nowMs >= existingRecord.transfer.dueAtMs else {
            return .rejected(.notYetDue)
        }
        guard DelayedTransfer.nonblank(response) else {
            return .rejected(.blankInput)
        }
        guard response.utf16.count <= DelayedTransfer.responseLimit else {
            return .rejected(.overLimit)
        }

        let updated = existingRecord.transfer.recordGuidedReplay(
            currentScope: scope,
            nowMs: nowMs,
            response: response
        )
        guard updated.guidedReplays.count == existingRecord.transfer.guidedReplays.count + 1,
              updated.evidence == existingRecord.transfer.evidence,
              let encodedData = try? JSONEncoder().encode(
                  DelayedTransferRecord(version: 1, scope: scope, transfer: updated)
              ) else {
            return .rejected(.writeFailed)
        }

        inFlightDelayedTransferKeys.insert(storageKey)
        defer { inFlightDelayedTransferKeys.remove(storageKey) }

        switch performFencedWrite(
            storageKey: storageKey,
            encodedData: encodedData,
            capturedToken: capturedToken,
            extraAuthorization: extraAuthorization
        ) {
        case .succeeded:
            return .recorded(updated)
        case .writeFailed:
            return .rejected(.writeFailed)
        case .writeCancelled:
            return .rejected(.writeCancelled)
        case .postWriteAuthorizationLost:
            return .rejected(.postWriteAuthorizationLost)
        }
    }

    private enum FencedWriteOutcome {
        case succeeded
        case writeFailed
        case writeCancelled
        case postWriteAuthorizationLost
    }

    private func performFencedWrite(
        storageKey: String,
        encodedData: Data,
        capturedToken: ProfileActivationToken,
        extraAuthorization: (@MainActor () -> Bool)?
    ) -> FencedWriteOutcome {
        let performAtomicWrite: @MainActor () -> Void = {
            self.defaults.set(encodedData, forKey: storageKey)
        }
        let writeResult: CommitWriteResult
        if let commitHook {
            writeResult = commitHook(storageKey, encodedData, performAtomicWrite)
        } else {
            performAtomicWrite()
            writeResult = .written
        }

        switch writeResult {
        case .failed:
            return .writeFailed
        case .cancelled:
            return .writeCancelled
        case .written:
            guard defaults.data(forKey: storageKey) == encodedData else {
                return .writeFailed
            }
            guard isTokenLiveCheck(capturedToken), extraAuthorization?() ?? true else {
                return .postWriteAuthorizationLost
            }
            return .succeeded
        }
    }
}

private extension TodayLearningSlot {
    var isConsistent: Bool {
        for attempt in [first, probe].compactMap({ $0 }) {
            guard !attempt.response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  attempt.response.utf16.count <= TodayLearningSlot.maxResponseUTF16 else {
                return false
            }
        }
        guard review == nil || first != nil,
              !probeHelpLogged || probe != nil,
              step == .probe || (probe == nil && probeDraft.isEmpty),
              step == .reading || (answers.count == 3 && mode == .text) else { return false }
        switch step {
        case .reading: return first == nil && draft.isEmpty
        case .writing: return true
        case .probe: return review != nil && (probe == nil || probe?.response == probeDraft)
        }
    }
}
